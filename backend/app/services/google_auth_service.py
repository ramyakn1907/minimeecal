import json
import os
import urllib.parse
from typing import Any, Dict, Optional

import requests
from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials

from app.config import settings
from app.security.credential_encryption import credential_cipher
from app.services.mongo_service import mongo_user_service
from app.utils.logging import logger

BASE_DIR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
VAULT_DIR = os.path.join(BASE_DIR, ".vault")
try:
    os.makedirs(VAULT_DIR, exist_ok=True)
except Exception:
    VAULT_DIR = os.path.join(os.getcwd(), ".vault")
    os.makedirs(VAULT_DIR, exist_ok=True)


class GoogleAuthService:
    """
    Handles Google OAuth2 authorization, token exchange, refresh,
    and user identity verification for Memories Diary + Google Drive.
    """

    def __init__(self):
        self.client_id = settings.GOOGLE_CLIENT_ID
        self.client_secret = settings.GOOGLE_CLIENT_SECRET
        self.redirect_uri = settings.GOOGLE_REDIRECT_URI
        self.scopes = [
            settings.USERINFO_EMAIL_SCOPE,
            settings.USERINFO_PROFILE_SCOPE,
            settings.GOOGLE_DRIVE_SCOPE,
        ]

    def generate_authorization_url(
        self,
        state: Optional[str] = None,
        login_hint: Optional[str] = None,
        require_consent: bool = False,
    ) -> Dict[str, str]:
        """Generates Google OAuth URL requesting offline access to acquire refresh token."""
        if not self.client_id or not self.client_secret:
            raise ValueError(
                "Google OAuth credentials (GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET) are not configured in backend/.env."
            )

        scope_str = " ".join(self.scopes)
        prompt_value = "consent select_account" if require_consent else "select_account"
        params = {
            "client_id": self.client_id,
            "redirect_uri": self.redirect_uri,
            "response_type": "code",
            "scope": scope_str,
            "access_type": "offline",
            "prompt": prompt_value,
            "state": state or "oauth_state",
        }
        if login_hint and login_hint.strip():
            params["login_hint"] = login_hint.strip()
        auth_url = f"https://accounts.google.com/o/oauth2/v2/auth?{urllib.parse.urlencode(params)}"
        return {
            "auth_url": auth_url,
            "authorization_url": auth_url,
            "state": state or "oauth_state",
            "mode": "google_oauth",
        }

    get_authorization_url = generate_authorization_url

    def exchange_code_for_tokens(self, code: str) -> Dict[str, Any]:
        """Exchanges authorization code for access and refresh tokens, and fetches user profile."""
        if not self.client_id or not self.client_secret:
            raise ValueError("Google OAuth credentials are not configured.")

        token_url = "https://oauth2.googleapis.com/token"
        token_payload = {
            "code": code,
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "redirect_uri": self.redirect_uri,
            "grant_type": "authorization_code",
        }
        resp = requests.post(token_url, data=token_payload, timeout=20)
        if resp.status_code != 200:
            error_data = {}
            try:
                error_data = resp.json()
            except Exception:
                pass
            err_msg = error_data.get("error_description") or error_data.get("error") or resp.text
            logger.error("Google token exchange error: %s", err_msg)
            raise Exception(f"Google token exchange failed: {err_msg}")

        tokens = resp.json()
        access_token = tokens["access_token"]
        new_refresh_token = (tokens.get("refresh_token") or "").strip()

        user_info_resp = requests.get(
            "https://www.googleapis.com/oauth2/v2/userinfo",
            headers={"Authorization": f"Bearer {access_token}"},
            timeout=15,
        )
        if user_info_resp.status_code != 200:
            raise Exception("Failed to fetch Google user profile info")
        user_info = user_info_resp.json()

        google_user_id = str(user_info.get("id") or "").strip()
        email = str(user_info.get("email") or "").strip().lower()
        account_id = google_user_id or email

        existing = self.get_user_vault_data(account_id, fallback_email=email) or {}
        existing_refresh_token = (existing.get("refresh_token") or "").strip()
        refresh_token = new_refresh_token or existing_refresh_token or None

        token_data = {
            "token": access_token,
            "refresh_token": refresh_token,
            "token_uri": "https://oauth2.googleapis.com/token",
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "scopes": self.scopes,
            "google_user_id": google_user_id,
            "email": email,
            "profile": user_info,
            "drive_connected": True,
        }

        self.save_user_credentials(account_id, token_data, fallback_email=email)

        return {
            "user_info": user_info,
            "user_id": google_user_id or email,
            "email": email,
            "name": user_info.get("name", "User"),
            "picture": user_info.get("picture", ""),
            "access_token": access_token,
            "has_refresh_token": bool(token_data.get("refresh_token")),
        }

    @staticmethod
    def _resolve_identifiers(
        identifier: str, fallback_email: Optional[str] = None
    ) -> tuple[str, Optional[str]]:
        user_id_attr = getattr(identifier, "user_id", "")
        email_attr = getattr(identifier, "email", "")
        primary_id = (str(user_id_attr).strip() if user_id_attr else str(identifier).strip())
        email = (
            fallback_email.strip().lower()
            if fallback_email
            else (str(email_attr).strip().lower() if email_attr else (primary_id.lower() if "@" in primary_id else None))
        )
        return primary_id, email

    def has_refresh_token(self, identifier: str, fallback_email: Optional[str] = None) -> bool:
        """Returns True if a valid non-empty refresh token is already stored for this user."""
        data = self.get_user_vault_data(identifier, fallback_email=fallback_email) or {}
        rt = str(data.get("refresh_token") or "").strip()
        return bool(rt and not rt.startswith("test_") and not rt.startswith("mock_"))

    def save_user_credentials(
        self,
        identifier: str,
        token_data: Dict[str, Any],
        fallback_email: Optional[str] = None,
    ):
        """Encrypts sensitive token data and saves to MongoDB vault (and local cache)."""
        primary_id, email = self._resolve_identifiers(identifier, fallback_email=fallback_email)
        if not token_data.get("refresh_token"):
            existing = self.get_user_vault_data(primary_id, fallback_email=email) or {}
            existing_rt = (existing.get("refresh_token") or "").strip()
            if existing_rt:
                token_data["refresh_token"] = existing_rt
        if email and "email" not in token_data:
            token_data["email"] = email

        serialized = json.dumps(token_data)
        encrypted = credential_cipher.encrypt(serialized)
        mongo_user_service.save_oauth_vault(primary_id, encrypted, email=email)
        try:
            vault_file = os.path.join(VAULT_DIR, f"{primary_id}.vault")
            with open(vault_file, "w", encoding="utf-8") as f:
                f.write(encrypted)
        except Exception as exc:
            logger.debug("Local vault cache write skipped for %s: %s", primary_id, str(exc))
        logger.info("Credentials securely stored for user: %s", primary_id)

    def _read_encrypted_vault(
        self, identifier: str, fallback_email: Optional[str] = None
    ) -> Optional[str]:
        primary_id, email = self._resolve_identifiers(identifier, fallback_email=fallback_email)
        mongo_vault = mongo_user_service.get_oauth_vault(primary_id, fallback_email=email)
        if mongo_vault:
            return mongo_vault

        vault_file = os.path.join(VAULT_DIR, f"{primary_id}.vault")
        if os.path.exists(vault_file):
            with open(vault_file, "r", encoding="utf-8") as f:
                encrypted = f.read().strip()
                if encrypted:
                    mongo_user_service.save_oauth_vault(primary_id, encrypted, email=email)
                return encrypted

        if email and email != primary_id:
            legacy_file = os.path.join(VAULT_DIR, f"{email}.vault")
            if os.path.exists(legacy_file):
                with open(legacy_file, "r", encoding="utf-8") as f:
                    encrypted = f.read().strip()
                    if encrypted:
                        mongo_user_service.save_oauth_vault(primary_id, encrypted, email=email)
                        try:
                            with open(vault_file, "w", encoding="utf-8") as mf:
                                mf.write(encrypted)
                        except Exception:
                            pass
                    return encrypted
        return None

    def get_user_vault_data(
        self, identifier: str, fallback_email: Optional[str] = None
    ) -> Optional[Dict[str, Any]]:
        try:
            encrypted = self._read_encrypted_vault(identifier, fallback_email=fallback_email)
            if not encrypted:
                return None
            decrypted = credential_cipher.decrypt(encrypted)
            return json.loads(decrypted)
        except Exception:
            return None

    def get_user_credentials(self, user_email: str) -> Optional[Credentials]:
        """Retrieves and decrypts user credentials, refreshing access token if expired."""
        try:
            token_data = self.get_user_vault_data(user_email)
            if not token_data:
                return None

            creds = Credentials(
                token=token_data.get("token"),
                refresh_token=token_data.get("refresh_token"),
                token_uri=token_data.get("token_uri", "https://oauth2.googleapis.com/token"),
                client_id=token_data.get("client_id", self.client_id),
                client_secret=token_data.get("client_secret", self.client_secret),
                scopes=token_data.get("scopes", self.scopes),
            )

            if (
                creds.expired
                and creds.refresh_token
                and not str(creds.refresh_token).startswith("test_")
                and not str(creds.refresh_token).startswith("mock_")
            ):
                try:
                    creds.refresh(Request())
                    token_data["token"] = creds.token
                    self.save_user_credentials(user_email, token_data)
                except Exception as ex:
                    logger.warning("Could not refresh token for %s: %s", user_email, str(ex))

            return creds
        except Exception as e:
            logger.error("Failed to load user credentials for %s: %s", user_email, str(e))
            return None

    def disconnect_drive(self, email: str):
        data = self.get_user_vault_data(email) or {}
        data["drive_connected"] = False
        self.save_user_credentials(email, data)

    def get_user_status(self, email: str) -> Dict[str, Any]:
        data = self.get_user_vault_data(email) or {}
        return {
            "email": email,
            "drive_connected": bool(data.get("token")) and data.get("drive_connected", True),
            "profile": data.get("profile", {"email": email, "name": email.split("@")[0].title()}),
        }


google_auth_service = GoogleAuthService()
