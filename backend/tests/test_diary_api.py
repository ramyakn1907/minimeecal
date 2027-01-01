import base64
from fastapi.testclient import TestClient

from app.main import app
from app.security.token_manager import create_access_token
from app.services.drive_storage_service import drive_storage_service

client = TestClient(app)


def _auth_header(email: str = "tester@example.com") -> dict:
    token = create_access_token(subject=email, claims={"email": email, "name": "Tester"})
    return {"Authorization": f"Bearer {token}"}


def test_health_check():
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.json()["status"] == "ok"


def test_diary_requires_auth():
    resp = client.get("/api/diary/status")
    assert resp.status_code == 401


def test_diary_crud_and_calendar_counts(monkeypatch):
    store = []
    photos_store = {}

    monkeypatch.setattr(drive_storage_service, "is_drive_connected", lambda _email: True)
    monkeypatch.setattr(drive_storage_service, "get_diary_entries", lambda _email: list(store))

    def fake_save(_email, entries):
        store.clear()
        store.extend(entries)
        return True

    def fake_upload(user_email, filename, content_bytes, mime_type="image/jpeg"):
        fid = f"drive_file_{len(photos_store) + 1}"
        photos_store[fid] = (content_bytes, mime_type)
        return {"drive_file_id": fid, "filename": filename, "mime_type": mime_type}

    def fake_download(_email, file_id):
        return photos_store.get(file_id)

    def fake_delete_photo(_email, file_id):
        return photos_store.pop(file_id, None) is not None

    monkeypatch.setattr(drive_storage_service, "save_diary_entries", fake_save)
    monkeypatch.setattr(drive_storage_service, "upload_diary_photo", fake_upload)
    monkeypatch.setattr(drive_storage_service, "download_diary_photo", fake_download)
    monkeypatch.setattr(drive_storage_service, "delete_diary_photo", fake_delete_photo)

    headers = _auth_header()

    # 1. Status
    status_resp = client.get("/api/diary/status", headers=headers)
    assert status_resp.status_code == 200
    assert status_resp.json()["connected"] is True

    # 2. Upload photo
    raw_img = base64.b64encode(b"fake-jpeg-bytes").decode()
    photo_resp = client.post(
        "/api/diary/photos",
        headers=headers,
        json={"filename": "sunset.jpg", "mime_type": "image/jpeg", "base64_data": raw_img},
    )
    assert photo_resp.status_code == 201
    photo = photo_resp.json()["photo"]
    assert photo["drive_file_id"] == "drive_file_1"

    # 3. Fetch photo
    get_photo = client.get(f"/api/diary/photos/{photo['drive_file_id']}", headers=headers)
    assert get_photo.status_code == 200
    assert get_photo.content == b"fake-jpeg-bytes"

    # 4. Create two entries on same date and one on another date
    c1 = client.post(
        "/api/diary/entries",
        headers=headers,
        json={
            "date": "2026-12-30",
            "title": "Morning Walk",
            "content": "Quiet coffee and sunrise.",
            "mood": "😌 Calm",
            "tags": ["morning", "#coffee"],
            "photos": [photo],
        },
    )
    assert c1.status_code == 201
    e1 = c1.json()["entry"]
    assert e1["tags"] == ["morning", "coffee"]

    c2 = client.post(
        "/api/diary/entries",
        headers=headers,
        json={
            "date": "2026-12-30",
            "title": "Evening Reflection",
            "content": "Grateful for today.",
            "mood": "✨ Grateful",
            "tags": ["gratitude"],
        },
    )
    assert c2.status_code == 201

    c3 = client.post(
        "/api/diary/entries",
        headers=headers,
        json={
            "date": "2026-12-29",
            "title": "Yesterday",
            "content": "Rainy afternoon.",
        },
    )
    assert c3.status_code == 201

    # 5. List by date + month counts
    list_date = client.get("/api/diary/entries?date=2026-12-30&month=2026-12", headers=headers)
    assert list_date.status_code == 200
    body = list_date.json()
    assert len(body["entries"]) == 2
    assert body["dates_with_counts"] == {"2026-12-30": 2, "2026-12-29": 1}
    assert body["total"] == 3

    # 6. Search
    search_resp = client.get("/api/diary/entries?search=sunrise", headers=headers)
    assert search_resp.status_code == 200
    assert len(search_resp.json()["entries"]) == 1

    # 7. Update entry (remove photo -> should delete from Drive)
    upd = client.put(
        f"/api/diary/entries/{e1['id']}",
        headers=headers,
        json={"title": "Updated Walk", "photos": []},
    )
    assert upd.status_code == 200
    assert upd.json()["entry"]["title"] == "Updated Walk"
    assert photo["drive_file_id"] not in photos_store

    # 8. Delete entry
    del_resp = client.delete(f"/api/diary/entries/{e1['id']}", headers=headers)
    assert del_resp.status_code == 200
    assert len(store) == 2


def test_diary_reminders_crud(monkeypatch):
    reminders_store = []
    monkeypatch.setattr(drive_storage_service, "is_drive_connected", lambda _email: True)
    monkeypatch.setattr(drive_storage_service, "get_diary_reminders", lambda _email: list(reminders_store))

    def fake_save_reminders(_email, reminders):
        reminders_store.clear()
        reminders_store.extend(reminders)
        return True

    monkeypatch.setattr(drive_storage_service, "save_diary_reminders", fake_save_reminders)
    headers = _auth_header()

    # Create yearly reminder
    c1 = client.post(
        "/api/diary/reminders",
        headers=headers,
        json={
            "date": "2024-12-30",
            "time": "09:30",
            "title": "Anniversary",
            "note": "Order flowers",
            "repeat_yearly": True,
        },
    )
    assert c1.status_code == 201
    rem = c1.json()["reminder"]
    assert rem["repeat_yearly"] is True

    # List with month filter (should map yearly reminder to 2026-12-30)
    listed = client.get("/api/diary/reminders?month=2026-12", headers=headers)
    assert listed.status_code == 200
    body = listed.json()
    assert body["total"] == 1
    assert body["dates_with_reminders"] == {"2026-12-30": 1}

    # Update reminder
    upd = client.put(
        f"/api/diary/reminders/{rem['id']}",
        headers=headers,
        json={"enabled": False, "title": "Updated Anniversary"},
    )
    assert upd.status_code == 200
    assert upd.json()["reminder"]["enabled"] is False
    assert upd.json()["reminder"]["title"] == "Updated Anniversary"

    # Delete reminder
    deleted = client.delete(f"/api/diary/reminders/{rem['id']}", headers=headers)
    assert deleted.status_code == 200
    assert len(reminders_store) == 0


def test_single_session_account_auth(monkeypatch):
    from app.security.credential_encryption import credential_cipher
    from app.services.mongo_service import (
        AccountAlreadyExistsError,
        AccountAlreadyLoggedInError,
        AccountAuthError,
        mongo_user_service,
    )

    accounts = {}

    async def fake_register(user_id, encrypted_password, name, device_id=""):
        uid = user_id.strip().lower()
        if uid in accounts:
            raise AccountAlreadyExistsError("User ID already exists.")
        accounts[uid] = {
            "user_id": uid,
            "encrypted_password": encrypted_password,
            "name": name,
            "is_logged_in": True,
            "active_device_id": device_id or "default_device",
            "active_session_id": "sess_1",
        }
        return {
            "user_id": uid,
            "name": name,
            "is_logged_in": True,
            "session_id": "sess_1",
        }

    async def fake_login(user_id, password, device_id, verify_password_fn, force_login=False):
        uid = user_id.strip().lower()
        doc = accounts.get(uid)
        if not doc or not verify_password_fn(password, doc["encrypted_password"]):
            raise AccountAuthError("Invalid User ID or password.")
        if doc["is_logged_in"] and not force_login and doc["active_device_id"] != device_id:
            raise AccountAlreadyLoggedInError("This account is already logged in on another device.")
        new_sess = "sess_2"
        doc["is_logged_in"] = True
        doc["active_device_id"] = device_id
        doc["active_session_id"] = new_sess
        return {"user_id": uid, "name": doc["name"], "is_logged_in": True, "session_id": new_sess}

    async def fake_validate(user_id, session_id):
        doc = accounts.get(user_id.strip().lower())
        if not doc:
            return False
        return doc["is_logged_in"] and doc["active_session_id"] == session_id

    async def fake_logout(user_id, device_id=""):
        doc = accounts.get(user_id.strip().lower())
        if doc:
            doc["is_logged_in"] = False
            doc["active_session_id"] = ""
        return True

    monkeypatch.setattr(mongo_user_service, "register_account", fake_register)
    monkeypatch.setattr(mongo_user_service, "login_account", fake_login)
    monkeypatch.setattr(mongo_user_service, "validate_account_session", fake_validate)
    monkeypatch.setattr(mongo_user_service, "logout_account", fake_logout)

    # 1. Register on device A
    reg = client.post(
        "/api/auth/register",
        json={"user_id": "kitty1", "password": "secret", "name": "Kitty", "device_id": "dev_a"},
    )
    assert reg.status_code == 200
    token_a = reg.json()["access_token"]

    # 2. Session valid on device A
    s1 = client.get("/api/auth/session", headers={"Authorization": f"Bearer {token_a}"})
    assert s1.status_code == 200

    # 3. Login on device B without force_login -> 409 conflict
    conflict = client.post(
        "/api/auth/login",
        json={"user_id": "kitty1", "password": "secret", "device_id": "dev_b", "force_login": False},
    )
    assert conflict.status_code == 409

    # 4. Login on device B with force_login=True -> 200 and invalidates device A
    takeover = client.post(
        "/api/auth/login",
        json={"user_id": "kitty1", "password": "secret", "device_id": "dev_b", "force_login": True},
    )
    assert takeover.status_code == 200
    token_b = takeover.json()["access_token"]

    s_a_after = client.get("/api/auth/session", headers={"Authorization": f"Bearer {token_a}"})
    assert s_a_after.status_code == 401
    s_b_after = client.get("/api/auth/session", headers={"Authorization": f"Bearer {token_b}"})
    assert s_b_after.status_code == 200

    # 5. Logout
    out = client.post("/api/auth/logout", json={"user_id": "kitty1", "device_id": "dev_b"})
    assert out.status_code == 200
    assert accounts["kitty1"]["is_logged_in"] is False


def test_recover_credentials_from_drive(monkeypatch):
    from app.services.mongo_service import mongo_user_service

    drive_files = {}
    logged_out_ids = []

    monkeypatch.setattr(drive_storage_service, "is_drive_connected", lambda _email: True)

    def fake_write(email, filename, data):
        drive_files[(email, filename)] = data
        return True

    def fake_read(email, filename):
        return drive_files.get((email, filename), [])

    async def fake_logout(user_id, device_id=""):
        logged_out_ids.append(user_id)
        return True

    monkeypatch.setattr(drive_storage_service, "write_json_file", fake_write)
    monkeypatch.setattr(drive_storage_service, "read_json_file", fake_read)
    monkeypatch.setattr(drive_storage_service, "read_json_file_anywhere", fake_read)
    monkeypatch.setattr(mongo_user_service, "logout_account", fake_logout)

    headers = _auth_header("driveuser@gmail.com")

    # Save credentials to Drive
    save_resp = client.post(
        "/api/auth/backup-credentials",
        headers=headers,
        json={"user_id": "kitty1", "password": "my_secret_pw", "name": "Kitty"},
    )
    assert save_resp.status_code == 200

    # Recover from Drive -> should return credentials and log out other sessions
    rec_resp = client.post("/api/auth/recover-from-drive", headers=headers)
    assert rec_resp.status_code == 200
    body = rec_resp.json()
    assert body["user_id"] == "kitty1"
    assert body["password"] == "my_secret_pw"
    assert body["logged_out_other_sessions"] is True
    assert "kitty1" in logged_out_ids
