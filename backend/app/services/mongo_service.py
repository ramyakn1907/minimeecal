import uuid
from datetime import datetime, timezone
from typing import Any, Callable, Dict, Optional

from motor.motor_asyncio import AsyncIOMotorClient, AsyncIOMotorDatabase
from pymongo import MongoClient

from app.config import settings
from app.utils.logging import logger


class AccountAlreadyExistsError(Exception):
    pass


class AccountAuthError(Exception):
    pass


class AccountAlreadyLoggedInError(Exception):
    pass


class MongoUnavailableError(Exception):
    pass


class MongoUserService:
    """MongoDB service for single-session account authentication (shared with Minimee)."""

    def __init__(self) -> None:
        self._client: Optional[AsyncIOMotorClient] = None
        self._sync_client: Optional[MongoClient] = None
        self._account_indexes_created: bool = False
        self._user_indexes_created: bool = False
        self._vault_indexes_created: bool = False
        self._pending_indexes_created: bool = False

    @property
    def is_configured(self) -> bool:
        return bool(settings.MONGODB_URI and settings.MONGODB_URI.strip())

    def _get_client(self) -> Optional[AsyncIOMotorClient]:
        if not self.is_configured:
            return None
        if self._client is None:
            self._client = AsyncIOMotorClient(
                settings.MONGODB_URI.strip(),
                serverSelectionTimeoutMS=10000,
                connectTimeoutMS=8000,
                socketTimeoutMS=10000,
            )
        return self._client

    def _get_db(self) -> Optional[AsyncIOMotorDatabase]:
        client = self._get_client()
        if client is None:
            return None
        return client[settings.MONGODB_DB_NAME]

    def _get_sync_db(self):
        if not self.is_configured:
            return None
        if self._sync_client is None:
            self._sync_client = MongoClient(
                settings.MONGODB_URI.strip(),
                serverSelectionTimeoutMS=10000,
                connectTimeoutMS=8000,
                socketTimeoutMS=10000,
            )
        return self._sync_client[settings.MONGODB_DB_NAME]

    async def ping(self) -> bool:
        try:
            client = self._get_client()
            if client is None:
                return False
            await client.admin.command("ping")
            return True
        except Exception as exc:
            logger.warning("MongoDB ping failed: %s", str(exc))
            return False

    def save_oauth_vault(self, account_id: str, encrypted_blob: str, email: Optional[str] = None) -> bool:
        norm_id = account_id.strip()
        norm_email = email.strip().lower() if email else (norm_id.lower() if "@" in norm_id else "")
        if not norm_id or not encrypted_blob:
            return False
        try:
            db = self._get_sync_db()
            if db is None:
                return False
            if not self._vault_indexes_created:
                db["oauth_vault"].create_index("account_id", unique=True, sparse=True)
                db["oauth_vault"].create_index("email", sparse=True)
                self._vault_indexes_created = True
            update_fields: Dict[str, Any] = {
                "account_id": norm_id,
                "vault": encrypted_blob,
                "updated_at": datetime.now(timezone.utc),
            }
            if norm_email:
                update_fields["email"] = norm_email
            db["oauth_vault"].update_one(
                {"account_id": norm_id},
                {"$set": update_fields},
                upsert=True,
            )
            return True
        except Exception as exc:
            logger.warning("MongoDB save_oauth_vault failed for %s: %s", norm_id, str(exc))
            return False

    def get_oauth_vault(self, account_id: str, fallback_email: Optional[str] = None) -> Optional[str]:
        norm_id = account_id.strip()
        norm_email = fallback_email.strip().lower() if fallback_email else (norm_id.lower() if "@" in norm_id else "")
        if not norm_id and not norm_email:
            return None
        try:
            db = self._get_sync_db()
            if db is None:
                return None
            if norm_id:
                doc = db["oauth_vault"].find_one({"account_id": norm_id}, {"vault": 1})
                if doc and doc.get("vault"):
                    return str(doc["vault"]).strip()
            if norm_email:
                doc = db["oauth_vault"].find_one({"email": norm_email}, {"vault": 1})
                if doc and doc.get("vault"):
                    return str(doc["vault"]).strip()
            return None
        except Exception as exc:
            logger.warning("MongoDB get_oauth_vault failed for %s: %s", norm_id, str(exc))
            return None

    async def save_pending_oauth(self, session_id: str, result: Dict[str, Any]) -> bool:
        if not session_id:
            return False
        try:
            db = self._get_db()
            if db is None:
                return False
            if not self._pending_indexes_created:
                await db["oauth_pending"].create_index("session_id", unique=True)
                await db["oauth_pending"].create_index("created_at", expireAfterSeconds=600)
                self._pending_indexes_created = True
            await db["oauth_pending"].update_one(
                {"session_id": session_id},
                {"$set": {"session_id": session_id, "result": result, "created_at": datetime.now(timezone.utc)}},
                upsert=True,
            )
            return True
        except Exception as exc:
            logger.warning("MongoDB save_pending_oauth failed: %s", str(exc))
            return False

    async def pop_pending_oauth(self, session_id: str) -> Optional[Dict[str, Any]]:
        if not session_id:
            return None
        try:
            db = self._get_db()
            if db is None:
                return None
            doc = await db["oauth_pending"].find_one_and_delete({"session_id": session_id})
            if doc and isinstance(doc.get("result"), dict):
                return doc["result"]
            return None
        except Exception as exc:
            logger.warning("MongoDB pop_pending_oauth failed: %s", str(exc))
            return None

    async def _ensure_account_indexes(self, db: AsyncIOMotorDatabase) -> None:
        if self._account_indexes_created:
            return
        await db["accounts"].create_index("user_id", unique=True)
        self._account_indexes_created = True

    async def record_user_login(
        self,
        profile: Dict[str, Any],
        auth_method: str = "google",
    ) -> bool:
        email = (profile.get("email") or "").strip().lower()
        if not email:
            return False
        now = datetime.now(timezone.utc)
        try:
            db = self._get_db()
            if db is None:
                return False
            if not self._user_indexes_created:
                await db["users"].create_index("email", unique=True)
                self._user_indexes_created = True
            await db["users"].update_one(
                {"email": email},
                {
                    "$set": {
                        "email": email,
                        "name": profile.get("name", "User"),
                        "picture": profile.get("picture", ""),
                        "google_id": profile.get("id", ""),
                        "last_login_at": now,
                        "last_auth_method": auth_method,
                    },
                    "$setOnInsert": {"first_login_at": now},
                    "$inc": {"login_count": 1},
                },
                upsert=True,
            )
            return True
        except Exception as exc:
            logger.warning("Failed to record user login in MongoDB for %s: %s", email, str(exc))
            return False

    async def register_account(
        self,
        user_id: str,
        encrypted_password: str,
        name: str,
        device_id: str = "",
    ) -> Dict[str, Any]:
        """Create a new user account in MongoDB and mark it logged in."""
        norm_id = user_id.strip().lower()
        now = datetime.now(timezone.utc)
        try:
            db = self._get_db()
            if db is None:
                raise MongoUnavailableError("Internet / database connection is required to create an account.")
            await self._ensure_account_indexes(db)
            existing = await db["accounts"].find_one({"user_id": norm_id})
            if existing is not None:
                raise AccountAlreadyExistsError("User ID already exists. Please sign in instead.")

            session_id = uuid.uuid4().hex
            doc = {
                "user_id": norm_id,
                "encrypted_password": encrypted_password,
                "name": name.strip() or norm_id,
                "is_logged_in": True,
                "active_device_id": device_id.strip() or "default_device",
                "active_session_id": session_id,
                "first_login_at": now,
                "last_login_at": now,
                "last_logout_at": None,
                "login_count": 1,
            }
            await db["accounts"].insert_one(doc)
            return {
                "user_id": norm_id,
                "name": doc["name"],
                "is_logged_in": True,
                "session_id": session_id,
            }
        except (AccountAlreadyExistsError, MongoUnavailableError):
            raise
        except Exception as exc:
            logger.error("MongoDB register_account failed for %s: %s", norm_id, str(exc))
            raise MongoUnavailableError("Unable to reach database. Please check your internet connection.")

    async def login_account(
        self,
        user_id: str,
        password: str,
        device_id: str,
        verify_password_fn: Callable[[str, str], bool],
        force_login: bool = False,
    ) -> Dict[str, Any]:
        """Authenticate user against MongoDB and enforce single-active-session lock."""
        norm_id = user_id.strip().lower()
        norm_device = device_id.strip() or "default_device"
        now = datetime.now(timezone.utc)
        try:
            db = self._get_db()
            if db is None:
                raise MongoUnavailableError("Internet / database connection is required to log in.")
            await self._ensure_account_indexes(db)
            user_doc = await db["accounts"].find_one({"user_id": norm_id})
            if user_doc is None:
                raise AccountAuthError("Invalid User ID or password.")

            if not verify_password_fn(password, user_doc.get("encrypted_password", "")):
                raise AccountAuthError("Invalid User ID or password.")

            if user_doc.get("is_logged_in") is True and not force_login:
                active_device = (user_doc.get("active_device_id") or "").strip()
                if active_device and active_device != norm_device:
                    raise AccountAlreadyLoggedInError(
                        "This account is already logged in on another device. Please log out there first."
                    )

            session_id = uuid.uuid4().hex
            await db["accounts"].update_one(
                {"user_id": norm_id},
                {
                    "$set": {
                        "is_logged_in": True,
                        "active_device_id": norm_device,
                        "active_session_id": session_id,
                        "last_login_at": now,
                    },
                    "$inc": {"login_count": 1},
                },
            )
            return {
                "user_id": norm_id,
                "name": user_doc.get("name", norm_id),
                "is_logged_in": True,
                "session_id": session_id,
            }
        except (AccountAuthError, AccountAlreadyLoggedInError, MongoUnavailableError):
            raise
        except Exception as exc:
            logger.error("MongoDB login_account failed for %s: %s", norm_id, str(exc))
            raise MongoUnavailableError("Unable to reach database. Please check your internet connection.")

    async def logout_account(self, user_id: str, device_id: str = "") -> bool:
        """Mark account as logged out in MongoDB."""
        norm_id = user_id.strip().lower()
        now = datetime.now(timezone.utc)
        try:
            db = self._get_db()
            if db is None:
                raise MongoUnavailableError("Internet / database connection is required to log out.")
            await self._ensure_account_indexes(db)
            await db["accounts"].update_one(
                {"user_id": norm_id},
                {
                    "$set": {
                        "is_logged_in": False,
                        "active_device_id": "",
                        "active_session_id": "",
                        "last_logout_at": now,
                    }
                },
            )
            return True
        except MongoUnavailableError:
            raise
        except Exception as exc:
            logger.error("MongoDB logout_account failed for %s: %s", norm_id, str(exc))
            raise MongoUnavailableError("Unable to reach database to log out. Please check your internet connection.")

    async def validate_account_session(self, user_id: str, session_id: str) -> bool:
        """Verify that the given session_id is still the active session for user_id."""
        if not session_id or not user_id:
            return True
        norm_id = user_id.strip().lower()
        try:
            db = self._get_db()
            if db is None:
                return True
            user_doc = await db["accounts"].find_one({"user_id": norm_id})
            if user_doc is None:
                return True
            return bool(
                user_doc.get("is_logged_in") is True
                and user_doc.get("active_session_id") == session_id
            )
        except Exception as exc:
            logger.warning("MongoDB validate_account_session failed for %s: %s", norm_id, str(exc))
            return True

    async def verify_account_credentials(
        self,
        user_id: str,
        password: str,
        verify_password_fn: Callable[[str, str], bool],
    ) -> bool:
        """Read-only check of user_id + password against MongoDB accounts without creating/locking a session."""
        norm_id = user_id.strip().lower()
        if not norm_id or not password:
            return False
        try:
            db = self._get_db()
            if db is None:
                return False
            user_doc = await db["accounts"].find_one({"user_id": norm_id})
            if user_doc is None:
                return False
            return bool(verify_password_fn(password, user_doc.get("encrypted_password", "")))
        except Exception as exc:
            logger.warning("MongoDB verify_account_credentials failed for %s: %s", norm_id, str(exc))
            return False


mongo_user_service = MongoUserService()
