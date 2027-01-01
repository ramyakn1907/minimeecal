import pytest
from fastapi.testclient import TestClient

from app.api.auth import (
    _decode_oauth_state,
    _hash_password,
    _sanitize_return_url,
    _sign_oauth_state,
    _verify_encrypted_password,
)
from app.config import Settings
from app.main import app
from app.security.credential_encryption import credential_cipher

client = TestClient(app)


def test_readiness_endpoint():
    resp = client.get("/health/ready")
    assert resp.status_code in (200, 503)
    assert "status" in resp.json()


def test_security_headers_present():
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.headers.get("x-content-type-options") == "nosniff"
    assert resp.headers.get("x-frame-options") == "DENY"


def test_password_hashing_and_legacy_fernet():
    hashed = _hash_password("my-secret-pw")
    assert hashed.startswith("pbkdf2_sha256$")
    assert _verify_encrypted_password("my-secret-pw", hashed) is True
    assert _verify_encrypted_password("wrong-pw", hashed) is False

    legacy = credential_cipher.encrypt("legacy-pw")
    assert _verify_encrypted_password("legacy-pw", legacy) is True
    assert _verify_encrypted_password("wrong-pw", legacy) is False


def test_oauth_state_signing_and_return_url_sanitization(monkeypatch):
    from app.config import settings

    monkeypatch.setattr(settings, "ALLOWED_ORIGINS", ["http://localhost:3000"])
    payload = {"purpose": "drive_diary", "session_id": "abc123", "return_url": "http://localhost:3000"}
    signed = _sign_oauth_state(payload)
    assert _decode_oauth_state(signed) == payload

    tampered = signed[:-4] + "0000"
    assert _decode_oauth_state(tampered) == {}

    assert _sanitize_return_url("https://evil.example.com/phish") == "http://localhost:3000"
    assert _sanitize_return_url("http://localhost:3000/app") == "http://localhost:3000/app"
    assert _sanitize_return_url("mobile_app") == "mobile_app"


def test_production_settings_validation_rejects_dev_defaults():
    prod_bad = Settings(APP_ENV="production")
    with pytest.raises(RuntimeError):
        prod_bad.validate_production_settings()


def test_allowed_origins_env_parsing(monkeypatch):
    monkeypatch.setenv("ALLOWED_ORIGINS", "https://memories-diary.onrender.com")
    assert Settings().ALLOWED_ORIGINS == ["https://memories-diary.onrender.com"]

    monkeypatch.setenv("ALLOWED_ORIGINS", "https://a.com, https://b.com")
    assert Settings().ALLOWED_ORIGINS == ["https://a.com", "https://b.com"]

    monkeypatch.setenv("ALLOWED_ORIGINS", '["https://c.com"]')
    assert Settings().ALLOWED_ORIGINS == ["https://c.com"]

    monkeypatch.setenv("ALLOWED_ORIGINS", "")
    assert Settings().ALLOWED_ORIGINS == []


def test_cors_preflight_allows_blissyglow_origins():
    for origin in ("https://blissyglow.com", "https://www.blissyglow.com"):
        resp = client.options(
            "/health",
            headers={
                "Origin": origin,
                "Access-Control-Request-Method": "POST",
                "Access-Control-Request-Headers": "Content-Type, Authorization",
            },
        )
        assert resp.status_code == 200
        assert resp.headers.get("access-control-allow-origin") == origin
        assert resp.headers.get("access-control-allow-credentials") == "true"


def test_oauth_consent_prompt_selection(monkeypatch, tmp_path):
    from app.services import google_auth_service as gas_module
    from app.services.google_auth_service import google_auth_service
    from app.services.mongo_service import mongo_user_service

    monkeypatch.setattr(gas_module, "VAULT_DIR", str(tmp_path))
    monkeypatch.setattr(mongo_user_service, "get_oauth_vault", lambda *a, **kw: None)
    monkeypatch.setattr(mongo_user_service, "save_oauth_vault", lambda *a, **kw: False)
    monkeypatch.setattr(google_auth_service, "client_id", "test-client-id")
    monkeypatch.setattr(google_auth_service, "client_secret", "test-client-secret")

    # First-time Drive connection (no login_hint) -> consent select_account
    resp_first = client.get("/api/auth/google/url?purpose=drive_diary")
    assert resp_first.status_code == 200
    assert "prompt=consent+select_account" in resp_first.json()["auth_url"]
    assert "access_type=offline" in resp_first.json()["auth_url"]

    # Normal returning-user login / reconnect -> select_account
    resp_login = client.get("/api/auth/google/url?purpose=login")
    assert resp_login.status_code == 200
    assert "prompt=select_account" in resp_login.json()["auth_url"]

    # Returning user with stored refresh token + login_hint -> select_account
    google_auth_service.save_user_credentials(
        "g_12345",
        {"token": "tok", "refresh_token": "rt_valid_123", "email": "user@example.com"},
        fallback_email="user@example.com",
    )
    # Force fallback lookup by email when login_hint is email
    assert google_auth_service.has_refresh_token("g_12345", fallback_email="user@example.com") is True
    resp_returning = client.get("/api/auth/google/url?purpose=drive_diary&login_hint=g_12345")
    assert resp_returning.status_code == 200
    assert "prompt=select_account" in resp_returning.json()["auth_url"]


def test_google_id_vault_migration_and_refresh_token_preservation(monkeypatch, tmp_path):
    from app.services import google_auth_service as gas_module
    from app.services.google_auth_service import google_auth_service
    from app.services.mongo_service import mongo_user_service

    monkeypatch.setattr(gas_module, "VAULT_DIR", str(tmp_path))
    monkeypatch.setattr(mongo_user_service, "get_oauth_vault", lambda *a, **kw: None)
    monkeypatch.setattr(mongo_user_service, "save_oauth_vault", lambda *a, **kw: False)

    # Simulate legacy user stored by email
    google_auth_service.save_user_credentials(
        "legacy@example.com",
        {"token": "old_tok", "refresh_token": "rt_legacy_keep", "profile": {"email": "legacy@example.com"}},
    )

    # Reading via Google user ID with email fallback migrates safely without losing refresh_token
    migrated = google_auth_service.get_user_vault_data("google_uid_999", fallback_email="legacy@example.com")
    assert migrated is not None
    assert migrated["refresh_token"] == "rt_legacy_keep"
    assert (tmp_path / "google_uid_999.vault").exists()
    assert (tmp_path / "legacy@example.com.vault").exists()

    # Saving new access token with empty/None refresh_token never overwrites existing valid refresh_token
    google_auth_service.save_user_credentials(
        "google_uid_999",
        {"token": "new_tok", "refresh_token": None, "email": "legacy@example.com"},
        fallback_email="legacy@example.com",
    )
    after_save = google_auth_service.get_user_vault_data("google_uid_999", fallback_email="legacy@example.com")
    assert after_save["token"] == "new_tok"
    assert after_save["refresh_token"] == "rt_legacy_keep"

