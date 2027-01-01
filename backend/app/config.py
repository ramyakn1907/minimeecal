import json
import os
from typing import Any, List, Union
from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

_ENV_FILE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), ".env")


_DEV_ENCRYPTION_KEY = "BpFkqx2QpyixKLnKEp3WByDne8qpKjEzlyUb7vuLkWA="
_DEV_JWT_SECRET = "dev-secret-jwt-key-min-32-characters-long-12345"


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=_ENV_FILE, env_file_encoding="utf-8", extra="ignore")

    APP_NAME: str = "MemoriesDiary"
    APP_VERSION: str = "1.0.0"
    APP_ENV: str = "development"
    DEBUG: bool = True
    PORT: int = 8000
    HOST: str = "0.0.0.0"
    FRONTEND_URL: str = "http://localhost:3000"

    ALLOWED_ORIGINS: Union[List[str], str] = [
        "https://blissyglow.com",
        "https://www.blissyglow.com",
        "http://localhost:3000",
        "http://127.0.0.1:3000",
        "http://localhost:8080",
        "http://10.0.2.2:8000",
    ]

    @field_validator("ALLOWED_ORIGINS", mode="before")
    @classmethod
    def parse_allowed_origins(cls, v: Any) -> List[str]:
        if isinstance(v, list):
            return [str(x).strip().rstrip("/") for x in v if str(x).strip()]
        if isinstance(v, str):
            s = v.strip()
            if not s:
                return []
            if s.startswith("["):
                try:
                    parsed = json.loads(s)
                    if isinstance(parsed, list):
                        return [str(x).strip().rstrip("/") for x in parsed if str(x).strip()]
                except Exception:
                    pass
            return [item.strip().rstrip("/") for item in s.split(",") if item.strip()]
        return []

    ENCRYPTION_KEY: str = Field(
        default="BpFkqx2QpyixKLnKEp3WByDne8qpKjEzlyUb7vuLkWA=",
        description="Fernet 32-byte urlsafe base64 key for encrypting credentials",
    )
    SECRET_KEY: str = "dev-secret-jwt-key-min-32-characters-long-12345"
    JWT_SECRET_KEY: str = "dev-secret-jwt-key-min-32-characters-long-12345"
    JWT_ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60 * 24 * 30  # 30 days

    # Google OAuth
    GOOGLE_CLIENT_ID: str = ""
    GOOGLE_CLIENT_SECRET: str = ""
    GOOGLE_REDIRECT_URI: str = "http://localhost:8000/api/auth/google/callback"

    # Drive settings
    DRIVE_FOLDER_NAME: str = "MemoriesDiary"

    # Scopes
    GOOGLE_DRIVE_SCOPE: str = "https://www.googleapis.com/auth/drive.file"
    USERINFO_EMAIL_SCOPE: str = "https://www.googleapis.com/auth/userinfo.email"
    USERINFO_PROFILE_SCOPE: str = "https://www.googleapis.com/auth/userinfo.profile"

    # MongoDB (for single-session account auth)
    MONGODB_URI: str = ""
    MONGODB_DB_NAME: str = "money_assistant"

    @property
    def is_production(self) -> bool:
        return self.APP_ENV.strip().lower() == "production"

    def validate_production_settings(self) -> None:
        """Fail fast if insecure development defaults are left active in production."""
        if not self.is_production:
            return
        errors = []
        if not self.ENCRYPTION_KEY or self.ENCRYPTION_KEY == _DEV_ENCRYPTION_KEY:
            errors.append("ENCRYPTION_KEY must be set to a unique production Fernet key.")
        jwt_key = self.JWT_SECRET_KEY or self.SECRET_KEY
        if not jwt_key or jwt_key == _DEV_JWT_SECRET or len(jwt_key) < 32:
            errors.append("JWT_SECRET_KEY must be set to a unique 32+ char production secret.")
        if not self.GOOGLE_CLIENT_ID or not self.GOOGLE_CLIENT_SECRET:
            errors.append("GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET must be configured.")
        if "localhost" in self.GOOGLE_REDIRECT_URI or "127.0.0.1" in self.GOOGLE_REDIRECT_URI:
            errors.append("GOOGLE_REDIRECT_URI must point to your public HTTPS production URL.")
        if "*" in self.ALLOWED_ORIGINS:
            errors.append("ALLOWED_ORIGINS must not contain '*' in production.")
        if errors:
            raise RuntimeError("Invalid production configuration:\n- " + "\n- ".join(errors))


settings = Settings()
