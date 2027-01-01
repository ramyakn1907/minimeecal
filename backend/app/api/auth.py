import asyncio
import base64
import hashlib
import hmac
import html
import json
import os
import time
import urllib.parse
import uuid
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field

from app.config import settings
from app.security.credential_encryption import credential_cipher
from app.security.token_manager import UserContext, get_current_user, token_manager
from app.services.drive_storage_service import drive_storage_service
from app.services.google_auth_service import google_auth_service
from app.services.mongo_service import (
    AccountAlreadyExistsError,
    AccountAlreadyLoggedInError,
    AccountAuthError,
    MongoUnavailableError,
    mongo_user_service,
)
from app.utils.logging import logger

router = APIRouter(prefix="/api/auth", tags=["Authentication & Google Drive"])

# Short-lived in-memory store for mobile/desktop OAuth polling (session_id -> result)
_PENDING_OAUTH_RESULTS: dict = {}


class AuthCallbackRequest(BaseModel):
    code: str
    state: Optional[str] = None


class AccountRegisterRequest(BaseModel):
    user_id: str = Field(..., min_length=3, max_length=100)
    password: str = Field(..., min_length=4, max_length=128)
    name: str = Field(..., min_length=1, max_length=100)
    device_id: str = Field(default="", max_length=128)


class AccountLoginRequest(BaseModel):
    user_id: str = Field(..., min_length=3, max_length=100)
    password: str = Field(..., min_length=1, max_length=128)
    device_id: str = Field(default="", max_length=128)
    force_login: bool = False


class AccountLogoutRequest(BaseModel):
    user_id: str = Field(..., min_length=1, max_length=100)
    device_id: str = Field(default="", max_length=128)


def _hash_password(plain_password: str) -> str:
    salt = os.urandom(16)
    digest = hashlib.pbkdf2_hmac("sha256", plain_password.encode("utf-8"), salt, 200_000)
    return f"pbkdf2_sha256${salt.hex()}${digest.hex()}"


def _verify_encrypted_password(plain_password: str, stored_password: str) -> bool:
    if not stored_password:
        return False
    if stored_password.startswith("pbkdf2_sha256$"):
        try:
            _, salt_hex, digest_hex = stored_password.split("$", 2)
            expected = hashlib.pbkdf2_hmac(
                "sha256", plain_password.encode("utf-8"), bytes.fromhex(salt_hex), 200_000
            )
            return hmac.compare_digest(expected.hex(), digest_hex)
        except Exception:
            return False
    try:
        decrypted = credential_cipher.decrypt(stored_password)
        return hmac.compare_digest(decrypted, plain_password)
    except Exception:
        return False


def _sanitize_return_url(return_url: Optional[str]) -> str:
    default_url = settings.FRONTEND_URL or "http://localhost:3000"
    if not return_url:
        return default_url
    cleaned = return_url.strip()
    if cleaned == "mobile_app":
        return "mobile_app"
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return default_url
    origin = f"{parsed.scheme}://{parsed.netloc}"
    if "*" in settings.ALLOWED_ORIGINS or origin in settings.ALLOWED_ORIGINS or origin == default_url.rstrip("/"):
        return cleaned
    return default_url


def _sign_oauth_state(payload: dict) -> str:
    encoded = base64.urlsafe_b64encode(json.dumps(payload, separators=(",", ":")).encode()).decode()
    secret = (settings.JWT_SECRET_KEY or settings.SECRET_KEY).encode("utf-8")
    sig = hmac.new(secret, encoded.encode("utf-8"), hashlib.sha256).hexdigest()
    return f"{encoded}.{sig}"


def _decode_oauth_state(state: Optional[str]) -> dict:
    if not state or state in ("oauth_state", "dev"):
        return {}
    try:
        if "." in state:
            encoded, sig = state.rsplit(".", 1)
            secret = (settings.JWT_SECRET_KEY or settings.SECRET_KEY).encode("utf-8")
            expected = hmac.new(secret, encoded.encode("utf-8"), hashlib.sha256).hexdigest()
            if not hmac.compare_digest(sig, expected):
                return {}
            return json.loads(base64.urlsafe_b64decode(encoded.encode()).decode())
        return json.loads(base64.urlsafe_b64decode(state.encode()).decode())
    except Exception:
        return {}


@router.post("/register")
async def register_account(request: AccountRegisterRequest):
    """Create a new User ID + hashed password account in MongoDB and mark logged in."""
    try:
        hashed_pw = _hash_password(request.password)
        account = await mongo_user_service.register_account(
            user_id=request.user_id,
            encrypted_password=hashed_pw,
            name=request.name,
            device_id=request.device_id,
        )
        jwt_token = token_manager.create_access_token(
            subject=account["user_id"],
            claims={
                "email": account["user_id"],
                "name": account["name"],
                "sub": account["user_id"],
                "session_id": account.get("session_id", ""),
            },
        )
        return {
            "status": "success",
            "access_token": jwt_token,
            "token_type": "bearer",
            "user": account,
        }
    except AccountAlreadyExistsError as e:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(e))
    except MongoUnavailableError as e:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(e))


@router.post("/login")
async def login_account(request: AccountLoginRequest):
    """Authenticate User ID + password against MongoDB and block concurrent logins."""
    try:
        account = await mongo_user_service.login_account(
            user_id=request.user_id,
            password=request.password,
            device_id=request.device_id,
            verify_password_fn=_verify_encrypted_password,
            force_login=request.force_login,
        )
        jwt_token = token_manager.create_access_token(
            subject=account["user_id"],
            claims={
                "email": account["user_id"],
                "name": account["name"],
                "sub": account["user_id"],
                "session_id": account.get("session_id", ""),
            },
        )
        return {
            "status": "success",
            "access_token": jwt_token,
            "token_type": "bearer",
            "user": account,
        }
    except AccountAuthError as e:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=str(e))
    except AccountAlreadyLoggedInError as e:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(e))
    except MongoUnavailableError as e:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(e))


@router.post("/logout")
async def logout_account(request: AccountLogoutRequest):
    """Mark User ID as logged out in MongoDB so they can log in elsewhere."""
    try:
        await mongo_user_service.logout_account(
            user_id=request.user_id,
            device_id=request.device_id,
        )
        return {"status": "success", "is_logged_in": False}
    except MongoUnavailableError as e:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(e))


class CredentialVerifyRequest(BaseModel):
    user_id: str = Field(..., min_length=1, max_length=100)
    password: str = Field(..., min_length=1, max_length=128)


@router.post("/verify-credentials")
async def verify_account_credentials_endpoint(request: CredentialVerifyRequest):
    """Read-only credential check for external download verification (does not lock device session)."""
    valid = await mongo_user_service.verify_account_credentials(
        user_id=request.user_id,
        password=request.password,
        verify_password_fn=_verify_encrypted_password,
    )
    if not valid:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid username or password.",
        )
    return {"status": "verified", "verified": True, "user_id": request.user_id.strip().lower()}


@router.get("/session")
async def verify_active_session(current_user=Depends(get_current_user)):
    """Lightweight endpoint to confirm the caller's session is still active."""
    return {"status": "active", "user_id": current_user.user_id}


class CredentialBackupRequest(BaseModel):
    user_id: str = Field(..., min_length=1, max_length=100)
    password: str = Field(..., min_length=1, max_length=128)
    name: str = Field(default="", max_length=100)


@router.post("/backup-credentials")
def backup_credentials_to_drive(
    payload: CredentialBackupRequest,
    user_email: str = Depends(get_current_user),
):
    """Stores Minimee account credentials in the user's private Google Drive folder for recovery."""
    if not drive_storage_service.is_drive_connected(user_email):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Google Drive is not connected.",
        )
    data = {
        "app": "Minimee",
        "user_id": payload.user_id.strip().lower(),
        "password": payload.password,
        "name": payload.name.strip(),
    }
    ok = drive_storage_service.write_json_file(user_email, "minimee_account.json", data)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to save credentials to Google Drive.",
        )
    return {"status": "saved"}


@router.post("/recover-from-drive")
async def recover_credentials_from_drive(user_email: str = Depends(get_current_user)):
    """Fetches saved Minimee User ID & password from Google Drive and logs out other active sessions."""
    if not drive_storage_service.is_drive_connected(user_email):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Google Drive is not connected.",
        )

    recovered_id = ""
    recovered_pw = ""
    recovered_name = ""

    account_doc = drive_storage_service.read_json_file(user_email, "minimee_account.json")
    if isinstance(account_doc, dict) and account_doc.get("user_id") and account_doc.get("password"):
        recovered_id = str(account_doc["user_id"]).strip().lower()
        recovered_pw = str(account_doc["password"])
        recovered_name = str(account_doc.get("name", "")).strip()

    if not recovered_id or not recovered_pw:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="No saved Minimee credentials found in your MemoriesDiary Google Drive folder yet. Sign in once with Google Drive connected to save them automatically.",
        )

    # Log out any other active sessions for this user_id in MongoDB
    try:
        await mongo_user_service.logout_account(user_id=recovered_id)
    except MongoUnavailableError as e:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(e))

    return {
        "status": "recovered",
        "user_id": recovered_id,
        "password": recovered_pw,
        "name": recovered_name,
        "logged_out_other_sessions": True,
    }


@router.get("/google/url")
def get_google_auth_url(
    state: Optional[str] = Query(None),
    purpose: str = Query("drive_diary"),
    return_url: Optional[str] = Query(None),
    login_hint: Optional[str] = Query(None),
    force_consent: Optional[bool] = Query(None),
):
    """Returns Google OAuth 2.0 authorization URL requesting Drive & user profile scopes."""
    encoded_state = state
    session_id = uuid.uuid4().hex
    if not encoded_state:
        payload = {
            "purpose": purpose,
            "return_url": _sanitize_return_url(return_url),
            "session_id": session_id,
        }
        encoded_state = _sign_oauth_state(payload)

    if force_consent is not None:
        require_consent = force_consent
    elif login_hint and login_hint.strip():
        require_consent = not google_auth_service.has_refresh_token(login_hint.strip())
    else:
        require_consent = purpose == "drive_diary"

    try:
        res = google_auth_service.get_authorization_url(
            encoded_state,
            login_hint=login_hint,
            require_consent=require_consent,
        )
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))

    res["session_id"] = session_id
    return res


@router.get("/google/poll")
async def poll_google_oauth_result(session_id: str = Query(...)):
    """Allows mobile/desktop clients to poll for completed browser OAuth results."""
    result = await mongo_user_service.pop_pending_oauth(session_id)
    if result:
        return {"status": "completed", **result}

    now = time.time()
    stale = [k for k, v in _PENDING_OAUTH_RESULTS.items() if now - v.get("ts", 0) > 600]
    for k in stale:
        _PENDING_OAUTH_RESULTS.pop(k, None)

    result = _PENDING_OAUTH_RESULTS.pop(session_id, None)
    if not result:
        return {"status": "pending"}
    return {"status": "completed", **result}


@router.get("/google/callback")
async def handle_google_callback_get(code: str = Query(...), state: Optional[str] = Query(None)):
    """Handles browser GET redirect from Google OAuth consent flow."""
    try:
        decoded = _decode_oauth_state(state)
        purpose = decoded.get("purpose", "drive_diary")
        return_url = _sanitize_return_url(decoded.get("return_url"))
        session_id = decoded.get("session_id", "")

        token_info = await asyncio.to_thread(google_auth_service.exchange_code_for_tokens, code)
        profile = token_info["user_info"]
        email = token_info["email"]
        google_user_id = token_info["user_id"]
        name = profile.get("name", "User")
        await mongo_user_service.record_user_login(profile, auth_method="google_oauth_get")
        user_ctx = UserContext(email=email, user_id=google_user_id, name=name)
        folder_id = await asyncio.to_thread(drive_storage_service.get_or_create_diary_folder, user_ctx)

        jwt_token = token_manager.create_access_token(
            subject=google_user_id,
            claims={"email": email, "name": name, "sub": google_user_id},
        )

        if session_id:
            pending_payload = {
                "token": jwt_token,
                "email": email,
                "name": name,
                "folder_id": str(folder_id or ""),
                "purpose": purpose,
                "ts": time.time(),
            }
            stored = await mongo_user_service.save_pending_oauth(session_id, pending_payload)
            if not stored:
                _PENDING_OAUTH_RESULTS[session_id] = pending_payload

        separator = "&" if "?" in return_url else "?"
        params = urllib.parse.urlencode({
            "token": jwt_token,
            "email": email,
            "name": name,
            "folder_id": str(folder_id or ""),
            "oauth_purpose": purpose,
        })
        app_url = f"{return_url.rstrip('/')}/{separator}{params}"

        if return_url == "mobile_app":
            action_html = (
                "<p>You can now switch back to the <strong>Memories Diary</strong> app — "
                "your Google Drive is connected!</p>"
            )
        else:
            action_html = f"""<p>Returning you back to <strong>Memories Diary</strong>...</p>
    <a href="{app_url}" id="return-btn" class="btn">Return to Memories Diary</a>
  <script>
    setTimeout(function() {{
      window.location.href = "{app_url}";
    }}, 800);
  </script>"""

        html_content = f"""<!DOCTYPE html>
<html>
<head>
  <title>Google Drive Connected - Memories Diary</title>
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <style>
    body {{ font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; display: flex; align-items: center; justify-content: center; height: 100vh; margin: 0; background-color: #FAF7F2; color: #2D2927; }}
    .card {{ background: white; padding: 2rem 2.5rem; border-radius: 1.5rem; box-shadow: 0 12px 30px -5px rgba(186,143,146,0.16); max-width: 460px; width: 90%; text-align: center; border: 1px solid #EBE3DA; }}
    .icon {{ width: 64px; height: 64px; background: #EAF4EE; color: #4F8A6E; border-radius: 50%; display: flex; align-items: center; justify-content: center; margin: 0 auto 1.25rem; font-size: 32px; }}
    h1 {{ font-size: 1.4rem; margin-bottom: 0.5rem; color: #2D2927; }}
    p {{ color: #6E6763; font-size: 0.95rem; line-height: 1.5; margin-bottom: 1.5rem; }}
    .user-pill {{ display: inline-flex; align-items: center; gap: 8px; background: #F5E9EA; color: #9F7376; padding: 6px 14px; border-radius: 9999px; font-weight: 600; font-size: 0.9rem; margin-bottom: 1.25rem; }}
    .btn {{ display: block; width: 100%; padding: 0.85rem; background: #BA8F92; color: white; text-decoration: none; border-radius: 0.75rem; font-weight: 600; box-sizing: border-box; transition: background 0.2s; }}
    .btn:hover {{ background: #9F7376; }}
  </style>
</head>
<body>
  <div class="card">
    <div class="icon">✓</div>
    <h1>Google Drive Connected!</h1>
    <div class="user-pill">{html.escape(name)} ({html.escape(email)})</div>
    {action_html}
  </div>
</body>
</html>"""
        return HTMLResponse(content=html_content)
    except Exception as e:
        logger.error("OAuth browser callback failed: %s", str(e))
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Google authentication failed: {str(e)}",
        )


@router.post("/google/callback")
async def handle_google_callback(request: AuthCallbackRequest):
    """Exchanges OAuth authorization code for Google tokens and returns JWT session token."""
    try:
        token_info = google_auth_service.exchange_code_for_tokens(request.code)
        profile = token_info["user_info"]
        email = token_info["email"]
        google_user_id = token_info["user_id"]
        user_ctx = UserContext(email=email, user_id=google_user_id, name=profile.get("name", "User"))
        folder_id = drive_storage_service.get_or_create_diary_folder(user_ctx)

        jwt_token = token_manager.create_access_token(
            subject=google_user_id,
            claims={"email": email, "name": profile.get("name", "User"), "sub": google_user_id},
        )

        return {
            "status": "success",
            "access_token": jwt_token,
            "token_type": "bearer",
            "user": profile,
            "drive_folder_id": folder_id,
            "drive_connected": True,
        }
    except Exception as e:
        logger.error("OAuth callback processing failed: %s", str(e))
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Google authentication failed: {str(e)}",
        )


@router.get("/me")
def get_current_user_profile(user_email: str = Depends(get_current_user)):
    """Returns authenticated user's profile and Google Drive connection status."""
    return google_auth_service.get_user_status(user_email)


@router.post("/disconnect")
def disconnect_drive(user_email: str = Depends(get_current_user)):
    """Disconnects Google Drive while preserving all diary files in the user's Drive."""
    google_auth_service.disconnect_drive(user_email)
    return {
        "status": "disconnected",
        "message": "Google Drive disconnected. Your memories in Google Drive were preserved.",
    }
