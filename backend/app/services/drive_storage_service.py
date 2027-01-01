import io
import json
import os
from typing import Any, Dict, List, Optional

from googleapiclient.discovery import build
from googleapiclient.http import MediaIoBaseDownload, MediaIoBaseUpload

from app.config import settings
from app.services.google_auth_service import google_auth_service
from app.utils.logging import logger

BASE_DIR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LOCAL_DATA_DIR = os.path.join(BASE_DIR, ".drive_data")
try:
    os.makedirs(LOCAL_DATA_DIR, exist_ok=True)
except Exception:
    LOCAL_DATA_DIR = os.path.join(os.getcwd(), ".drive_data")
    os.makedirs(LOCAL_DATA_DIR, exist_ok=True)


class DriveStorageService:
    """
    Manages the user's Memories Diary data and photos stored inside their
    dedicated Google Drive folder, with a local JSON sync cache.
    """

    DIARY_FILENAME = "diary_entries.json"
    DIARY_REMINDERS_FILENAME = "diary_reminders.json"
    DIARY_PHOTOS_FOLDER = "MemoriesDiary_Photos"

    def __init__(self):
        self.folder_name = settings.DRIVE_FOLDER_NAME

    def _get_drive_client(self, user_email: str):
        """Returns authenticated Google Drive API service or None if not connected."""
        creds = google_auth_service.get_user_credentials(user_email)
        if creds and creds.token and not creds.token.startswith("test_") and not creds.token.startswith("mock_"):
            try:
                return build("drive", "v3", credentials=creds, cache_discovery=False)
            except Exception as e:
                logger.warning("Could not build Google Drive client: %s", str(e))
        return None

    def _get_user_local_dir(self, user_email: str) -> str:
        """Returns the isolated local cache folder path for this user."""
        safe_email = user_email.replace("@", "_at_").replace(".", "_")
        path = os.path.join(LOCAL_DATA_DIR, safe_email, self.folder_name)
        os.makedirs(path, exist_ok=True)
        return path

    def is_drive_connected(self, user_email: str) -> bool:
        """Returns True only when a real Google Drive API client can be built for this user."""
        return self._get_drive_client(user_email) is not None

    def get_or_create_diary_folder(self, user_email: str) -> str:
        """Locates or creates the dedicated MemoriesDiary folder in the user's Drive."""
        drive = self._get_drive_client(user_email)
        if drive:
            try:
                query = (
                    f"name = '{self.folder_name}' "
                    "and mimeType = 'application/vnd.google-apps.folder' "
                    "and trashed = false"
                )
                response = drive.files().list(q=query, spaces="drive", fields="files(id, name)").execute()
                files = response.get("files", [])
                if files:
                    return files[0]["id"]

                folder_metadata = {
                    "name": self.folder_name,
                    "mimeType": "application/vnd.google-apps.folder",
                }
                folder = drive.files().create(body=folder_metadata, fields="id").execute()
                folder_id = folder.get("id")
                logger.info("Created dedicated Drive folder %s for %s", folder_id, user_email)
                return folder_id
            except Exception as e:
                logger.error("Error connecting to Google Drive API: %s", str(e))

        return f"local_folder_{user_email}"

    def get_or_create_diary_photos_folder(self, user_email: str) -> Optional[str]:
        """Finds or creates the MemoriesDiary_Photos subfolder inside the user's Drive folder."""
        drive = self._get_drive_client(user_email)
        if not drive:
            return None
        try:
            parent_id = self.get_or_create_diary_folder(user_email)
            if str(parent_id).startswith("local_folder_"):
                return None
            query = (
                f"name = '{self.DIARY_PHOTOS_FOLDER}' "
                f"and '{parent_id}' in parents "
                f"and mimeType = 'application/vnd.google-apps.folder' "
                f"and trashed = false"
            )
            response = drive.files().list(q=query, spaces="drive", fields="files(id, name)").execute()
            files = response.get("files", [])
            if files:
                return files[0]["id"]

            folder_metadata = {
                "name": self.DIARY_PHOTOS_FOLDER,
                "mimeType": "application/vnd.google-apps.folder",
                "parents": [parent_id],
            }
            folder = drive.files().create(body=folder_metadata, fields="id").execute()
            return folder.get("id")
        except Exception as e:
            logger.error("Error getting/creating diary photos folder for %s: %s", user_email, str(e))
            return None

    def read_json_file(self, user_email: str, filename: str) -> Optional[Any]:
        """Reads and parses a JSON file from the user's Drive folder or local cache."""
        drive = self._get_drive_client(user_email)
        user_dir = self._get_user_local_dir(user_email)
        local_path = os.path.join(user_dir, filename)

        if drive:
            try:
                folder_id = self.get_or_create_diary_folder(user_email)
                query = f"name = '{filename}' and trashed = false"
                if not str(folder_id).startswith("local_folder_"):
                    query = f"name = '{filename}' and '{folder_id}' in parents and trashed = false"
                response = drive.files().list(q=query, spaces="drive", fields="files(id, name)").execute()
                files = response.get("files", [])
                if files:
                    file_id = files[0]["id"]
                    request = drive.files().get_media(fileId=file_id)
                    fh = io.BytesIO()
                    downloader = MediaIoBaseDownload(fh, request)
                    done = False
                    while not done:
                        _, done = downloader.next_chunk()
                    fh.seek(0)
                    content = json.loads(fh.read().decode("utf-8"))
                    with open(local_path, "w", encoding="utf-8") as f:
                        json.dump(content, f, indent=2, ensure_ascii=False)
                    return content
            except Exception as e:
                logger.warning("Drive read failed for %s: %s. Reading from local cache.", filename, str(e))

        if os.path.exists(local_path):
            try:
                with open(local_path, "r", encoding="utf-8") as f:
                    return json.load(f)
            except Exception as e:
                logger.error("Error reading local JSON file %s: %s", local_path, str(e))
                return None

        return []

    def write_json_file(self, user_email: str, filename: str, data: Any) -> bool:
        """Safely writes data to the JSON file both locally and in Google Drive."""
        user_dir = self._get_user_local_dir(user_email)
        local_path = os.path.join(user_dir, filename)

        temp_path = f"{local_path}.tmp"
        try:
            with open(temp_path, "w", encoding="utf-8") as f:
                json.dump(data, f, indent=2, ensure_ascii=False)
            os.replace(temp_path, local_path)
        except Exception as e:
            logger.error("Failed to write local JSON file %s: %s", filename, str(e))
            if os.path.exists(temp_path):
                os.remove(temp_path)
            return False

        drive = self._get_drive_client(user_email)
        if drive:
            try:
                folder_id = self.get_or_create_diary_folder(user_email)
                query = f"name = '{filename}' and trashed = false"
                if not str(folder_id).startswith("local_folder_"):
                    query = f"name = '{filename}' and '{folder_id}' in parents and trashed = false"
                response = drive.files().list(q=query, spaces="drive", fields="files(id, name)").execute()
                files = response.get("files", [])

                media = MediaIoBaseUpload(
                    io.BytesIO(json.dumps(data, indent=2, ensure_ascii=False).encode("utf-8")),
                    mimetype="application/json",
                )

                if files:
                    file_id = files[0]["id"]
                    drive.files().update(fileId=file_id, media_body=media).execute()
                else:
                    file_metadata: Dict[str, Any] = {"name": filename}
                    if not str(folder_id).startswith("local_folder_"):
                        file_metadata["parents"] = [folder_id]
                    drive.files().create(body=file_metadata, media_body=media, fields="id").execute()
                logger.info("Successfully synced %s to Google Drive for %s", filename, user_email)
            except Exception as e:
                logger.warning("Drive sync failed for %s (saved locally): %s", filename, str(e))
                return False

        return True

    def get_diary_entries(self, user_email: str) -> List[Dict[str, Any]]:
        data = self.read_json_file(user_email, self.DIARY_FILENAME)
        return data if isinstance(data, list) else []

    def save_diary_entries(self, user_email: str, entries: List[Dict[str, Any]]) -> bool:
        return self.write_json_file(user_email, self.DIARY_FILENAME, entries)

    def get_diary_reminders(self, user_email: str) -> List[Dict[str, Any]]:
        data = self.read_json_file(user_email, self.DIARY_REMINDERS_FILENAME)
        return data if isinstance(data, list) else []

    def save_diary_reminders(self, user_email: str, reminders: List[Dict[str, Any]]) -> bool:
        return self.write_json_file(user_email, self.DIARY_REMINDERS_FILENAME, reminders)

    def read_json_file_anywhere(self, user_email: str, filename: str) -> Optional[Any]:
        """Reads a JSON file by name from any folder in the user's Google Drive (e.g. MoneyAssistant or MemoriesDiary)."""
        drive = self._get_drive_client(user_email)
        if drive:
            try:
                query = f"name = '{filename}' and trashed = false"
                response = drive.files().list(
                    q=query,
                    spaces="drive",
                    fields="files(id, name, modifiedTime)",
                    orderBy="modifiedTime desc",
                ).execute()
                files = response.get("files", [])
                if files:
                    file_id = files[0]["id"]
                    request = drive.files().get_media(fileId=file_id)
                    fh = io.BytesIO()
                    downloader = MediaIoBaseDownload(fh, request)
                    done = False
                    while not done:
                        _, done = downloader.next_chunk()
                    fh.seek(0)
                    return json.loads(fh.read().decode("utf-8"))
            except Exception as e:
                logger.warning("Drive anywhere read failed for %s: %s", filename, str(e))
        return self.read_json_file(user_email, filename)

    def upload_diary_photo(
        self,
        user_email: str,
        filename: str,
        content_bytes: bytes,
        mime_type: str = "image/jpeg",
    ) -> Optional[Dict[str, Any]]:
        """Uploads a diary photo directly to the user's Google Drive MemoriesDiary_Photos folder."""
        drive = self._get_drive_client(user_email)
        if not drive:
            return None
        photos_folder_id = self.get_or_create_diary_photos_folder(user_email)
        if not photos_folder_id:
            return None
        try:
            file_metadata = {
                "name": filename,
                "parents": [photos_folder_id],
            }
            media = MediaIoBaseUpload(io.BytesIO(content_bytes), mimetype=mime_type, resumable=False)
            uploaded = (
                drive.files()
                .create(
                    body=file_metadata,
                    media_body=media,
                    fields="id, name, mimeType",
                )
                .execute()
            )
            return {
                "drive_file_id": uploaded.get("id"),
                "filename": uploaded.get("name", filename),
                "mime_type": uploaded.get("mimeType", mime_type),
            }
        except Exception as e:
            logger.error("Failed to upload diary photo %s to Drive: %s", filename, str(e))
            return None

    def download_diary_photo(self, user_email: str, drive_file_id: str) -> Optional[tuple[bytes, str]]:
        """Downloads a diary photo's bytes and mimeType from Google Drive."""
        drive = self._get_drive_client(user_email)
        if not drive:
            return None
        try:
            meta = drive.files().get(fileId=drive_file_id, fields="mimeType, trashed").execute()
            if meta.get("trashed"):
                return None
            mime_type = meta.get("mimeType") or "image/jpeg"
            request = drive.files().get_media(fileId=drive_file_id)
            fh = io.BytesIO()
            downloader = MediaIoBaseDownload(fh, request)
            done = False
            while not done:
                _, done = downloader.next_chunk()
            return fh.getvalue(), mime_type
        except Exception as e:
            logger.warning("Failed to download diary photo %s from Drive: %s", drive_file_id, str(e))
            return None

    def delete_diary_photo(self, user_email: str, drive_file_id: str) -> bool:
        """Deletes a diary photo from Google Drive."""
        drive = self._get_drive_client(user_email)
        if not drive or not drive_file_id:
            return False
        try:
            drive.files().delete(fileId=drive_file_id).execute()
            return True
        except Exception as e:
            logger.warning("Failed to delete diary photo %s from Drive: %s", drive_file_id, str(e))
            return False


drive_storage_service = DriveStorageService()
