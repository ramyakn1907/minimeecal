from contextlib import asynccontextmanager
from fastapi import FastAPI, Request, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from app.api import auth, diary
from app.config import settings
from app.services.mongo_service import mongo_user_service


@asynccontextmanager
async def lifespan(_app: FastAPI):
    settings.validate_production_settings()
    yield


app = FastAPI(
    title=settings.APP_NAME,
    version=settings.APP_VERSION,
    description="Standalone Memories Diary backend backed by Google Drive.",
    docs_url=None if settings.is_production else "/docs",
    redoc_url=None if settings.is_production else "/redoc",
    openapi_url=None if settings.is_production else "/openapi.json",
    lifespan=lifespan,
)


@app.middleware("http")
async def add_security_headers(request: Request, call_next):
    response = await call_next(request)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["X-Frame-Options"] = "DENY"
    response.headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
    return response


_REQUIRED_CORS_ORIGINS = [
    "https://blissyglow.com",
    "https://www.blissyglow.com",
]
_cors_origins = [
    origin for origin in dict.fromkeys([*settings.ALLOWED_ORIGINS, *_REQUIRED_CORS_ORIGINS])
    if origin and origin != "*"
]

app.add_middleware(
    CORSMiddleware,
    allow_origins=_cors_origins,
    allow_credentials=True,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["*"],
)

app.include_router(auth.router)
app.include_router(diary.router)


@app.get("/health")
def health_check():
    return {
        "status": "ok",
        "app": settings.APP_NAME,
        "version": settings.APP_VERSION,
        "env": settings.APP_ENV,
    }


@app.get("/health/ready")
async def readiness_check():
    if not mongo_user_service.is_configured:
        return {"status": "ready", "database": "not_configured"}
    ok = await mongo_user_service.ping()
    if not ok:
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={"status": "unavailable", "database": "unreachable"},
        )
    return {"status": "ready", "database": "connected"}
