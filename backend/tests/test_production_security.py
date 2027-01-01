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
