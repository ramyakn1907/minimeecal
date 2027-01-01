import logging
import re
import sys

SENSITIVE_PATTERNS = [
    (re.compile(r"ya29\.[a-zA-Z0-9_\-]+", re.IGNORECASE), "[REDACTED_GOOGLE_TOKEN]"),
    (re.compile(r"bearer\s+[a-zA-Z0-9_\-\.]+", re.IGNORECASE), "Bearer [REDACTED_BEARER_TOKEN]"),
    (re.compile(r"client_secret[=:\"\'\s]*[a-zA-Z0-9_\-]+", re.IGNORECASE), "client_secret=[REDACTED]"),
]


class RedactingFormatter(logging.Formatter):
    """Formatter that strips sensitive credentials and tokens from logs."""

    def format(self, record: logging.LogRecord) -> str:
        orig_msg = super().format(record)
        redacted_msg = orig_msg
        for pattern, replacement in SENSITIVE_PATTERNS:
            redacted_msg = pattern.sub(replacement, redacted_msg)
        return redacted_msg


def setup_logging(debug: bool = False) -> logging.Logger:
    level = logging.DEBUG if debug else logging.INFO
    log = logging.getLogger("memories_diary")
    log.setLevel(level)

    if not log.handlers:
        handler = logging.StreamHandler(sys.stdout)
        handler.setLevel(level)
        formatter = RedactingFormatter(
            fmt="%(asctime)s [%(levelname)s] [%(name)s:%(funcName)s:%(lineno)d] - %(message)s",
            datefmt="%Y-%m-%d %H:%M:%S",
        )
        handler.setFormatter(formatter)
        log.addHandler(handler)

    return log


logger = setup_logging()
