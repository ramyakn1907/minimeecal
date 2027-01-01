import asyncio
import base64
import re
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response, status
from pydantic import BaseModel, Field

from app.security.token_manager import get_current_user, token_manager
from app.services.drive_storage_service import drive_storage_service

router = APIRouter(prefix="/api/diary", tags=["Memories Diary (Google Drive)"])

DATE_PATTERN = re.compile(r"^\d{4}-\d{2}-\d{2}$")
MONTH_PATTERN = re.compile(r"^\d{4}-\d{2}$")
TIME_PATTERN = re.compile(r"^(?:[01]\d|2[0-3]):[0-5]\d$")
MAX_PHOTO_BYTES = 15 * 1024 * 1024  # 15 MB


class DiaryPhoto(BaseModel):
    id: str = Field(default_factory=lambda: str(uuid.uuid4()))
    drive_file_id: str
    filename: str = "memory.jpg"
    mime_type: str = "image/jpeg"
    caption: str = ""


class DiaryPhotoUploadRequest(BaseModel):
    filename: str = "memory.jpg"
    mime_type: str = "image/jpeg"
    base64_data: str
    caption: str = ""


class DiaryEntryCreate(BaseModel):
    date: str = Field(..., description="Entry date in YYYY-MM-DD format")
    title: str = Field(default="", max_length=200)
    content: str = Field(default="", max_length=20000)
    mood: str = Field(default="", max_length=64)
    tags: List[str] = Field(default_factory=list)
    photos: List[DiaryPhoto] = Field(default_factory=list, max_length=1)


class DiaryEntryUpdate(BaseModel):
    date: Optional[str] = None
    title: Optional[str] = Field(default=None, max_length=200)
    content: Optional[str] = Field(default=None, max_length=20000)
    mood: Optional[str] = Field(default=None, max_length=64)
    tags: Optional[List[str]] = None
    photos: Optional[List[DiaryPhoto]] = Field(default=None, max_length=1)


class DiaryReminderCreate(BaseModel):
    date: str = Field(..., description="Reminder date in YYYY-MM-DD format")
    time: str = Field(default="09:00", description="Reminder time in HH:MM 24h format")
    title: str = Field(..., min_length=1, max_length=200)
    note: str = Field(default="", max_length=1000)
    repeat_yearly: bool = False
    enabled: bool = True


class DiaryReminderUpdate(BaseModel):
    date: Optional[str] = None
    time: Optional[str] = None
    title: Optional[str] = Field(default=None, min_length=1, max_length=200)
    note: Optional[str] = Field(default=None, max_length=1000)
    repeat_yearly: Optional[bool] = None
    enabled: Optional[bool] = None


_OWNER_DRIVE_LOCKS: Dict[str, asyncio.Lock] = {}


def _get_owner_lock(owner_user_id: str) -> asyncio.Lock:
    key = owner_user_id.strip().lower()
    lock = _OWNER_DRIVE_LOCKS.get(key)
    if lock is None:
        lock = asyncio.Lock()
        _OWNER_DRIVE_LOCKS[key] = lock
    return lock


def _require_drive_connected(user_email: str) -> None:
    if not drive_storage_service.is_drive_connected(user_email):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Google Drive is not connected. Connect Google Drive to use Memories Diary.",
        )


def _validate_date(date_str: str) -> str:
    cleaned = date_str.strip()
    if not DATE_PATTERN.match(cleaned):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid date format. Expected YYYY-MM-DD.",
        )
    try:
        datetime.strptime(cleaned, "%Y-%m-%d")
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid calendar date.",
        )
    return cleaned


def _validate_time(time_str: str) -> str:
    cleaned = time_str.strip()
    if not TIME_PATTERN.match(cleaned):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid time format. Expected HH:MM (24-hour).",
        )
    return cleaned


def _clean_tags(tags: List[str]) -> List[str]:
    seen = set()
    cleaned: List[str] = []
    for raw in tags:
        tag = str(raw).strip().lstrip("#")
        if tag and tag.lower() not in seen:
            seen.add(tag.lower())
            cleaned.append(tag[:40])
    return cleaned[:15]


@router.get("/status")
def get_diary_status(user_email: str = Depends(get_current_user)):
    """Checks whether Google Drive is connected for Memories Diary."""
    connected = drive_storage_service.is_drive_connected(user_email)
    entries_count = 0
    if connected:
        entries_count = len(drive_storage_service.get_diary_entries(user_email))
    return {
        "connected": connected,
        "account_email": user_email,
        "folder_name": drive_storage_service.folder_name,
        "entries_count": entries_count,
    }


@router.get("/entries")
async def list_diary_entries(
    date: Optional[str] = Query(None, description="Filter by exact date YYYY-MM-DD"),
    month: Optional[str] = Query(None, description="Filter calendar counts/entries by YYYY-MM"),
    search: Optional[str] = Query(None, description="Search title, content, mood, or tags"),
    user_email: str = Depends(get_current_user),
):
    """Lists Memories Diary entries from Google Drive, with calendar date counts."""
    _require_drive_connected(user_email)
    all_entries = await asyncio.to_thread(drive_storage_service.get_diary_entries, user_email)

    dates_with_counts: Dict[str, int] = {}
    for entry in all_entries:
        entry_date = str(entry.get("date", "")).strip()
        if entry_date:
            if month and MONTH_PATTERN.match(month) and not entry_date.startswith(month):
                continue
            dates_with_counts[entry_date] = dates_with_counts.get(entry_date, 0) + 1

    filtered = [dict(raw_entry) for raw_entry in all_entries]

    if date:
        target_date = _validate_date(date)
        filtered = [e for e in filtered if str(e.get("date", "")).strip() == target_date]
    elif month and MONTH_PATTERN.match(month):
        filtered = [e for e in filtered if str(e.get("date", "")).strip().startswith(month)]

    if search and search.strip():
        q = search.strip().lower()
        filtered = [
            e
            for e in filtered
            if q in str(e.get("title", "")).lower()
            or q in str(e.get("content", "")).lower()
            or q in str(e.get("mood", "")).lower()
            or any(q in str(t).lower() for t in (e.get("tags") or []))
        ]

    filtered.sort(
        key=lambda e: (str(e.get("date", "")), str(e.get("created_at", ""))),
        reverse=True,
    )

    return {
        "entries": filtered,
        "dates_with_counts": dates_with_counts,
        "total": len(all_entries),
    }


@router.post("/entries", status_code=status.HTTP_201_CREATED)
async def create_diary_entry(
    payload: DiaryEntryCreate,
    user_email: str = Depends(get_current_user),
):
    """Creates a new Memories Diary post on Google Drive."""
    _require_drive_connected(user_email)
    valid_date = _validate_date(payload.date)
    if not payload.content.strip() and not payload.title.strip() and not payload.photos:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Please write something or attach a photo for this memory.",
        )

    now = datetime.now(timezone.utc).isoformat()
    entry: Dict[str, Any] = {
        "id": str(uuid.uuid4()),
        "date": valid_date,
        "title": payload.title.strip(),
        "content": payload.content.strip(),
        "mood": payload.mood.strip(),
        "tags": _clean_tags(payload.tags),
        "photos": [p.model_dump() for p in payload.photos],
        "created_at": now,
        "updated_at": now,
    }

    async with _get_owner_lock(user_email):
        entries = await asyncio.to_thread(drive_storage_service.get_diary_entries, user_email)
        entries.insert(0, entry)
        ok = await asyncio.to_thread(drive_storage_service.save_diary_entries, user_email, entries)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to save memory to Google Drive.",
        )

    return {"entry": entry}


@router.put("/entries/{entry_id}")
async def update_diary_entry(
    entry_id: str,
    payload: DiaryEntryUpdate,
    user_email: str = Depends(get_current_user),
):
    """Updates an existing Memories Diary post in Google Drive."""
    _require_drive_connected(user_email)
    removed_file_ids: List[str] = []
    async with _get_owner_lock(user_email):
        entries = await asyncio.to_thread(drive_storage_service.get_diary_entries, user_email)
        idx = next((i for i, e in enumerate(entries) if str(e.get("id")) == entry_id), -1)
        if idx < 0:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Memory not found.")

        existing = dict(entries[idx])
        if payload.date is not None:
            existing["date"] = _validate_date(payload.date)
        if payload.title is not None:
            existing["title"] = payload.title.strip()
        if payload.content is not None:
            existing["content"] = payload.content.strip()
        if payload.mood is not None:
            existing["mood"] = payload.mood.strip()
        if payload.tags is not None:
            existing["tags"] = _clean_tags(payload.tags)

        if payload.photos is not None:
            old_ids = {
                str(p.get("drive_file_id"))
                for p in (existing.get("photos") or [])
                if p.get("drive_file_id")
            }
            new_ids = {p.drive_file_id for p in payload.photos if p.drive_file_id}
            removed_file_ids = list(old_ids - new_ids)
            existing["photos"] = [p.model_dump() for p in payload.photos]

        existing["updated_at"] = datetime.now(timezone.utc).isoformat()
        entries[idx] = existing

        ok = await asyncio.to_thread(drive_storage_service.save_diary_entries, user_email, entries)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to update memory in Google Drive.",
        )

    for fid in removed_file_ids:
        await asyncio.to_thread(drive_storage_service.delete_diary_photo, user_email, fid)

    return {"entry": existing}


@router.delete("/entries/{entry_id}")
async def delete_diary_entry(
    entry_id: str,
    user_email: str = Depends(get_current_user),
):
    """Deletes a Memories Diary post and its photos from Google Drive."""
    _require_drive_connected(user_email)
    async with _get_owner_lock(user_email):
        entries = await asyncio.to_thread(drive_storage_service.get_diary_entries, user_email)
        target = next((e for e in entries if str(e.get("id")) == entry_id), None)
        if not target:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Memory not found.")

        remaining = [e for e in entries if str(e.get("id")) != entry_id]
        ok = await asyncio.to_thread(drive_storage_service.save_diary_entries, user_email, remaining)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to delete memory from Google Drive.",
        )

    for photo in target.get("photos") or []:
        fid = photo.get("drive_file_id")
        if fid:
            await asyncio.to_thread(drive_storage_service.delete_diary_photo, user_email, str(fid))

    return {"status": "deleted", "id": entry_id}


@router.post("/photos", status_code=status.HTTP_201_CREATED)
def upload_diary_photo(
    payload: DiaryPhotoUploadRequest,
    user_email: str = Depends(get_current_user),
):
    """Uploads a photo to the user's Google Drive MemoriesDiary_Photos folder."""
    _require_drive_connected(user_email)
    raw_b64 = payload.base64_data.strip()
    if "," in raw_b64 and raw_b64.startswith("data:"):
        raw_b64 = raw_b64.split(",", 1)[1]

    try:
        content_bytes = base64.b64decode(raw_b64, validate=True)
    except Exception:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid base64 image data.",
        )

    if len(content_bytes) > MAX_PHOTO_BYTES:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail="Photo exceeds 15 MB limit.",
        )

    safe_name = re.sub(r"[^a-zA-Z0-9._-]", "_", payload.filename.strip() or "memory.jpg")
    uploaded = drive_storage_service.upload_diary_photo(
        user_email=user_email,
        filename=f"{uuid.uuid4().hex[:8]}_{safe_name}",
        content_bytes=content_bytes,
        mime_type=payload.mime_type or "image/jpeg",
    )
    if not uploaded or not uploaded.get("drive_file_id"):
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to upload photo to Google Drive.",
        )

    photo = DiaryPhoto(
        id=str(uuid.uuid4()),
        drive_file_id=uploaded["drive_file_id"],
        filename=uploaded["filename"],
        mime_type=uploaded["mime_type"],
        caption=payload.caption.strip(),
    )
    return {"photo": photo.model_dump()}


@router.get("/photos/{file_id}")
async def get_diary_photo(
    file_id: str,
    request: Request,
    token: Optional[str] = Query(None),
):
    """Streams a diary photo from Google Drive for authenticated display."""
    auth_header = request.headers.get("Authorization", "")
    raw_token = ""
    if auth_header.lower().startswith("bearer "):
        raw_token = auth_header[7:].strip()
    elif token:
        raw_token = token.strip()

    if not raw_token:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Authentication required")

    claims = token_manager.decode_access_token(raw_token)
    user_email = claims.get("email") or claims.get("sub")
    if not user_email:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid token")

    _require_drive_connected(user_email)
    result = await asyncio.to_thread(drive_storage_service.download_diary_photo, user_email, file_id)
    if not result:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Photo not found in Google Drive.")

    img_bytes, mime_type = result
    return Response(
        content=img_bytes,
        media_type=mime_type,
        headers={"Cache-Control": "private, max-age=3600"},
    )


# =============================================================================
# IMPORTANT DATE REMINDERS (GOOGLE DRIVE)
# =============================================================================
@router.get("/reminders")
async def list_diary_reminders(
    month: Optional[str] = Query(None, description="Optional YYYY-MM filter for calendar counts"),
    user_email: str = Depends(get_current_user),
):
    """Lists important date reminders from Google Drive."""
    _require_drive_connected(user_email)
    all_reminders = await asyncio.to_thread(drive_storage_service.get_diary_reminders, user_email)

    dates_with_reminders: Dict[str, int] = {}
    for rem in all_reminders:
        if rem.get("enabled", True) is not True:
            continue
        rem_date = str(rem.get("date", "")).strip()
        if not rem_date:
            continue
        if rem.get("repeat_yearly") and month and MONTH_PATTERN.match(month):
            if rem_date[5:7] == month[5:7]:
                mapped_date = f"{month[:4]}-{rem_date[5:]}"
                dates_with_reminders[mapped_date] = dates_with_reminders.get(mapped_date, 0) + 1
            continue
        if month and MONTH_PATTERN.match(month) and not rem_date.startswith(month):
            continue
        dates_with_reminders[rem_date] = dates_with_reminders.get(rem_date, 0) + 1

    sorted_reminders = sorted(
        [dict(r) for r in all_reminders],
        key=lambda r: (str(r.get("date", "")), str(r.get("time", "09:00"))),
    )

    return {
        "reminders": sorted_reminders,
        "dates_with_reminders": dates_with_reminders,
        "total": len(sorted_reminders),
    }


@router.post("/reminders", status_code=status.HTTP_201_CREATED)
async def create_diary_reminder(
    payload: DiaryReminderCreate,
    user_email: str = Depends(get_current_user),
):
    """Creates a new important date reminder on Google Drive."""
    _require_drive_connected(user_email)
    valid_date = _validate_date(payload.date)
    valid_time = _validate_time(payload.time)
    title = payload.title.strip()
    if not title:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Reminder title is required.")

    now = datetime.now(timezone.utc).isoformat()
    reminder: Dict[str, Any] = {
        "id": str(uuid.uuid4()),
        "date": valid_date,
        "time": valid_time,
        "title": title,
        "note": payload.note.strip(),
        "repeat_yearly": payload.repeat_yearly,
        "enabled": payload.enabled,
        "created_at": now,
        "updated_at": now,
    }

    async with _get_owner_lock(user_email):
        reminders = await asyncio.to_thread(drive_storage_service.get_diary_reminders, user_email)
        reminders.append(reminder)
        ok = await asyncio.to_thread(drive_storage_service.save_diary_reminders, user_email, reminders)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to save reminder to Google Drive.",
        )

    return {"reminder": reminder}


@router.put("/reminders/{reminder_id}")
async def update_diary_reminder(
    reminder_id: str,
    payload: DiaryReminderUpdate,
    user_email: str = Depends(get_current_user),
):
    """Updates an existing important date reminder on Google Drive."""
    _require_drive_connected(user_email)
    async with _get_owner_lock(user_email):
        reminders = await asyncio.to_thread(drive_storage_service.get_diary_reminders, user_email)
        idx = next((i for i, r in enumerate(reminders) if str(r.get("id")) == reminder_id), -1)
        if idx < 0:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Reminder not found.")

        existing = dict(reminders[idx])
        if payload.date is not None:
            existing["date"] = _validate_date(payload.date)
        if payload.time is not None:
            existing["time"] = _validate_time(payload.time)
        if payload.title is not None:
            cleaned_title = payload.title.strip()
            if not cleaned_title:
                raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Reminder title cannot be empty.")
            existing["title"] = cleaned_title
        if payload.note is not None:
            existing["note"] = payload.note.strip()
        if payload.repeat_yearly is not None:
            existing["repeat_yearly"] = payload.repeat_yearly
        if payload.enabled is not None:
            existing["enabled"] = payload.enabled

        existing["updated_at"] = datetime.now(timezone.utc).isoformat()
        reminders[idx] = existing
        ok = await asyncio.to_thread(drive_storage_service.save_diary_reminders, user_email, reminders)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to update reminder in Google Drive.",
        )

    return {"reminder": existing}


@router.delete("/reminders/{reminder_id}")
async def delete_diary_reminder(
    reminder_id: str,
    user_email: str = Depends(get_current_user),
):
    """Deletes an important date reminder from Google Drive."""
    _require_drive_connected(user_email)
    async with _get_owner_lock(user_email):
        reminders = await asyncio.to_thread(drive_storage_service.get_diary_reminders, user_email)
        target = next((r for r in reminders if str(r.get("id")) == reminder_id), None)
        if not target:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Reminder not found.")

        remaining = [r for r in reminders if str(r.get("id")) != reminder_id]
        ok = await asyncio.to_thread(drive_storage_service.save_diary_reminders, user_email, remaining)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to delete reminder from Google Drive.",
        )

    return {"status": "deleted", "id": reminder_id}
