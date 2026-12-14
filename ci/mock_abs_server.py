#!/usr/bin/env python3
"""A tiny fake Audiobookshelf server for CI end-to-end tests.

Implements just enough of the ABS API (same JSON shapes as server v2.39) for the app to sign in,
browse, stream audio (with HTTP Range support), sync progress and manage bookmarks. Audio is
generated sine tones (WAV); covers are generated solid-colour PNGs.

Usage: mock_abs_server.py [port]
"""

import json
import math
import re
import struct
import sys
import threading
import time
import uuid
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 13378
ACCESS_TOKEN = "access-token-1"
REFRESH_TOKEN = "refresh-token-1"
LIBRARY_ID = "lib_books"
TRACK_SECONDS = 90
LOCK = threading.Lock()


def now_ms():
    return int(time.time() * 1000)


# ---------------------------------------------------------------- media generation

def make_wav(seconds, freq):
    rate = 8000
    frames = bytearray()
    for i in range(int(seconds * rate)):
        sample = int(3000 * math.sin(2 * math.pi * freq * i / rate))
        frames += struct.pack("<h", sample)
    header = b"RIFF" + struct.pack("<I", 36 + len(frames)) + b"WAVE"
    header += b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16)
    header += b"data" + struct.pack("<I", len(frames))
    return bytes(header + frames)


def make_png(size, rgb_top, rgb_bottom):
    rows = []
    for y in range(size):
        t = y / (size - 1)
        color = bytes(int(rgb_top[i] + (rgb_bottom[i] - rgb_top[i]) * t) for i in range(3))
        rows.append(b"\x00" + color * size)
    raw = b"".join(rows)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


AUDIO = make_wav(TRACK_SECONDS, 220)

# ---------------------------------------------------------------- catalogue

AUTHORS = [
    {"id": "aut_1", "name": "Mara Ellison"},
    {"id": "aut_2", "name": "Theo Vance"},
    {"id": "aut_3", "name": "Priya Raman"},
]
SERIES = [{"id": "ser_1", "name": "The Tidewater Chronicles"}]
PALETTE = [
    ((32, 76, 110), (12, 30, 48)), ((150, 60, 40), (60, 20, 14)), ((60, 110, 70), (20, 44, 28)),
    ((110, 70, 140), (40, 24, 60)), ((180, 140, 60), (80, 56, 20)), ((40, 120, 130), (10, 44, 50)),
    ((160, 50, 90), (60, 16, 34)), ((90, 90, 100), (30, 30, 36)),
]
TITLES = [
    ("The Lighthouse Keeper", 0, 1, "1"), ("Salt and Starlight", 0, 1, "2"), ("Harbor of Glass", 0, 1, "3"),
    ("Quiet Engines", 1, None, None), ("A Field Guide to Small Hours", 2, None, None),
    ("The Cartographer's Daughter", 2, None, None), ("Northbound", 1, None, None), ("Paper Moons", 0, None, None),
]


def build_books():
    books = []
    for index, (title, author_index, series_flag, sequence) in enumerate(TITLES):
        item_id = f"li_{index + 1}"
        tracks, chapters = [], []
        for t in range(2):
            tracks.append({
                "index": t + 1, "ino": f"{index + 1}{t + 1}", "startOffset": t * TRACK_SECONDS,
                "duration": TRACK_SECONDS, "title": f"Part {t + 1}.wav",
                "contentUrl": f"/api/items/{item_id}/file/{index + 1}{t + 1}", "mimeType": "audio/wav",
                "codec": "pcm_s16le", "metadata": {"filename": f"Part {t + 1}.wav", "ext": ".wav", "size": len(AUDIO)},
            })
        chapter_length = TRACK_SECONDS * 2 / 3
        for c in range(3):
            chapters.append({"id": c, "start": c * chapter_length, "end": (c + 1) * chapter_length,
                             "title": ["Arrival", "The Long Night", "Morning Tide"][c]})
        author = AUTHORS[author_index]
        series = [{"id": SERIES[0]["id"], "name": SERIES[0]["name"], "sequence": sequence}] if series_flag else []
        books.append({
            "id": item_id, "ino": str(index), "libraryId": LIBRARY_ID, "mediaType": "book",
            "addedAt": now_ms() - index * 86_400_000, "updatedAt": now_ms(), "isMissing": False, "isInvalid": False,
            "palette": PALETTE[index % len(PALETTE)],
            "media": {
                "id": f"book_{index + 1}", "libraryItemId": item_id, "coverPath": f"/covers/{item_id}.png",
                "duration": TRACK_SECONDS * 2, "size": len(AUDIO) * 2, "numTracks": 2, "numChapters": 3,
                "tags": [], "chapters": chapters, "tracks": tracks,
                "metadata": {
                    "title": title, "subtitle": None, "authors": [author], "narrators": ["Sam Okafor"],
                    "series": series, "genres": ["Fiction", "Literary"], "publishedYear": str(2015 + index),
                    "publisher": "Harbor Lane Audio", "language": "English",
                    "description": f"<p>{title} is a calm, atmospheric story used to exercise the PersonalAudio app in CI.</p>",
                    "authorName": author["name"], "narratorName": "Sam Okafor",
                    "seriesName": f"{SERIES[0]['name']} #{sequence}" if series_flag else "",
                },
            },
        })
    return books


BOOKS = build_books()
BOOKS_BY_ID = {b["id"]: b for b in BOOKS}
COVERS = {b["id"]: make_png(240, *b["palette"]) for b in BOOKS}

STATE = {
    "progress": {
        "li_1": {"id": "prog_1", "libraryItemId": "li_1", "duration": 180, "progress": 0.35, "currentTime": 63,
                 "isFinished": False, "lastUpdate": now_ms()},
        "li_4": {"id": "prog_4", "libraryItemId": "li_4", "duration": 180, "progress": 0.7, "currentTime": 126,
                 "isFinished": False, "lastUpdate": now_ms() - 1000},
    },
    "bookmarks": [{"libraryItemId": "li_1", "title": "The Long Night · 0:12", "time": 72, "createdAt": now_ms()}],
    "sessions": {},
}


def strip(book):
    return {k: v for k, v in book.items() if k != "palette"}


def minified(book):
    b = strip(book)
    media = dict(b["media"])
    meta = dict(media["metadata"])
    for key in ("authors", "narrators", "series"):
        meta.pop(key, None)
    media["metadata"] = meta
    for key in ("chapters", "tracks", "libraryItemId"):
        media.pop(key, None)
    b["media"] = media
    return b


def user_json(with_tokens=False):
    user = {
        "id": "usr_demo", "username": "demo", "type": "admin", "token": "legacy-token",
        "mediaProgress": list(STATE["progress"].values()), "bookmarks": STATE["bookmarks"],
    }
    if with_tokens:
        user["accessToken"] = ACCESS_TOKEN
        user["refreshToken"] = REFRESH_TOKEN
    return user


def shelves():
    in_progress = [minified(BOOKS_BY_ID[i]) for i in sorted(STATE["progress"], key=lambda k: -STATE["progress"][k]["lastUpdate"])
                   if not STATE["progress"][i].get("isFinished")]
    series_books = [minified(b) for b in BOOKS if b["media"]["metadata"]["series"]]
    return [
        {"id": "continue-listening", "label": "Continue Listening", "type": "book", "entities": in_progress, "total": len(in_progress)},
        {"id": "recently-added", "label": "Recently Added", "type": "book", "entities": [minified(b) for b in BOOKS], "total": len(BOOKS)},
        {"id": "recent-series", "label": "Recent Series", "type": "series",
         "entities": [{"id": SERIES[0]["id"], "name": SERIES[0]["name"], "books": series_books}], "total": 1},
        {"id": "discover", "label": "Discover", "type": "book", "entities": [minified(b) for b in reversed(BOOKS)], "total": len(BOOKS)},
        {"id": "newest-authors", "label": "Newest Authors", "type": "authors",
         "entities": [dict(a, numBooks=sum(1 for b in BOOKS if b["media"]["metadata"]["authors"][0]["id"] == a["id"])) for a in AUTHORS],
         "total": len(AUTHORS)},
    ]


# ---------------------------------------------------------------- HTTP handling

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stdout.write("%s %s\n" % (self.command, self.path))
        sys.stdout.flush()

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        if not length:
            return {}
        try:
            return json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return {}

    def send_json(self, payload, status=200):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_status(self, status, text=None):
        data = (text or ("OK" if status == 200 else "Error")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_bytes(self, data, content_type):
        start, end = 0, len(data) - 1
        status = 200
        range_header = self.headers.get("Range")
        if range_header:
            match = re.match(r"bytes=(\d*)-(\d*)", range_header)
            if match:
                if match.group(1):
                    start = int(match.group(1))
                    if match.group(2):
                        end = min(int(match.group(2)), end)
                elif match.group(2):
                    start = max(0, len(data) - int(match.group(2)))
                status = 206
        chunk = data[start:end + 1]
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(len(chunk)))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(chunk)

    def authorized(self, query):
        header = self.headers.get("Authorization", "")
        token = header[7:] if header.startswith("Bearer ") else (query.get("token") or [None])[0]
        return token == ACCESS_TOKEN

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PATCH(self):
        self.route("PATCH")

    def do_DELETE(self):
        self.route("DELETE")

    def route(self, method):
        url = urlparse(self.path)
        path = url.path
        query = parse_qs(url.query)

        # ---- unauthenticated
        if path == "/status":
            return self.send_json({"app": "audiobookshelf", "serverVersion": "2.39.0", "isInit": True, "authMethods": ["local"]})
        if path == "/ping":
            return self.send_json({"success": True})
        if path == "/login" and method == "POST":
            body = self.body()
            if body.get("username") == "demo" and body.get("password") == "demo":
                return self.send_json({"user": user_json(with_tokens=True), "userDefaultLibraryId": LIBRARY_ID,
                                       "serverSettings": {"version": "2.39.0"}})
            return self.send_status(401, "Unauthorized")
        if path == "/auth/refresh" and method == "POST":
            if self.headers.get("x-refresh-token") == REFRESH_TOKEN:
                return self.send_json({"user": user_json(with_tokens=True)})
            return self.send_status(401)
        if path == "/logout":
            return self.send_status(200)
        m = re.match(r"^/public/session/([^/]+)/track/(\d+)$", path)
        if m:
            if m.group(1) not in STATE["sessions"]:
                return self.send_status(404)
            return self.send_bytes(AUDIO, "audio/wav")

        # ---- authenticated API
        if not path.startswith("/api/"):
            return self.send_status(404)
        m = re.match(r"^/api/items/([^/]+)/cover$", path)
        if m and m.group(1) in COVERS:
            if not self.authorized(query):
                return self.send_status(401)
            return self.send_bytes(COVERS[m.group(1)], "image/png")
        if not self.authorized(query):
            return self.send_status(401, "Unauthorized")

        if path == "/api/me":
            return self.send_json(user_json())
        if path == "/api/libraries":
            return self.send_json({"libraries": [
                {"id": LIBRARY_ID, "name": "Audiobooks", "mediaType": "book", "displayOrder": 1, "icon": "audiobookshelf"},
                {"id": "lib_pods", "name": "Podcasts", "mediaType": "podcast", "displayOrder": 2, "icon": "podcast"},
            ]})
        if path == f"/api/libraries/{LIBRARY_ID}/personalized":
            return self.send_json(shelves())
        if path == f"/api/libraries/{LIBRARY_ID}/items":
            limit = int((query.get("limit") or ["50"])[0])
            page = int((query.get("page") or ["0"])[0])
            items = [minified(b) for b in BOOKS]
            if query.get("sort", [""])[0] == "addedAt" and query.get("desc", ["0"])[0] == "1":
                items.sort(key=lambda b: -b["addedAt"])
            if query.get("filter", [""])[0].startswith("series."):
                items = [dict(i, media=dict(i["media"], metadata=dict(i["media"]["metadata"],
                         series={"id": SERIES[0]["id"], "name": SERIES[0]["name"], "sequence": BOOKS_BY_ID[i["id"]]["media"]["metadata"]["series"][0]["sequence"]})))
                         for i in items if BOOKS_BY_ID[i["id"]]["media"]["metadata"]["series"]]
            return self.send_json({"results": items[page * limit:(page + 1) * limit], "total": len(items), "limit": limit, "page": page})
        if path == f"/api/libraries/{LIBRARY_ID}/series":
            books = [minified(b) for b in BOOKS if b["media"]["metadata"]["series"]]
            return self.send_json({"results": [{"id": SERIES[0]["id"], "name": SERIES[0]["name"], "books": books}], "total": 1})
        if path == f"/api/libraries/{LIBRARY_ID}/authors":
            authors = [dict(a, numBooks=sum(1 for b in BOOKS if b["media"]["metadata"]["authors"][0]["id"] == a["id"])) for a in AUTHORS]
            return self.send_json({"results": authors, "total": len(authors)})
        if path == f"/api/libraries/{LIBRARY_ID}/collections":
            return self.send_json({"results": [{"id": "col_1", "name": "Road Trip", "books": [strip(BOOKS[0]), strip(BOOKS[3])]}], "total": 1})
        if path == f"/api/libraries/{LIBRARY_ID}/search":
            q = (query.get("q") or [""])[0].lower()
            matches = [b for b in BOOKS if q in b["media"]["metadata"]["title"].lower() or q in b["media"]["metadata"]["authorName"].lower()]
            return self.send_json({"book": [{"libraryItem": minified(b), "matchKey": "title", "matchText": b["media"]["metadata"]["title"]} for b in matches],
                                   "narrators": [], "tags": [], "genres": [], "series": [],
                                   "authors": [a for a in AUTHORS if q in a["name"].lower()]})
        m = re.match(r"^/api/authors/([^/]+)$", path)
        if m:
            author = next((a for a in AUTHORS if a["id"] == m.group(1)), None)
            if not author:
                return self.send_status(404)
            items = [minified(b) for b in BOOKS if b["media"]["metadata"]["authors"][0]["id"] == author["id"]]
            return self.send_json(dict(author, libraryItems=items, series=[]))
        if re.match(r"^/api/authors/[^/]+/image$", path):
            return self.send_status(404)
        m = re.match(r"^/api/items/([^/]+)$", path)
        if m and m.group(1) in BOOKS_BY_ID:
            item = strip(BOOKS_BY_ID[m.group(1)])
            if m.group(1) in STATE["progress"]:
                item["userMediaProgress"] = STATE["progress"][m.group(1)]
            return self.send_json(item)
        m = re.match(r"^/api/items/([^/]+)/play$", path)
        if m and method == "POST" and m.group(1) in BOOKS_BY_ID:
            book = strip(BOOKS_BY_ID[m.group(1)])
            session_id = str(uuid.uuid4())
            with LOCK:
                STATE["sessions"][session_id] = m.group(1)
            current = STATE["progress"].get(m.group(1), {}).get("currentTime", 0)
            return self.send_json({
                "id": session_id, "userId": "usr_demo", "libraryId": LIBRARY_ID, "libraryItemId": book["id"],
                "mediaType": "book", "displayTitle": book["media"]["metadata"]["title"],
                "displayAuthor": book["media"]["metadata"]["authorName"], "duration": book["media"]["duration"],
                "playMethod": 0, "mediaPlayer": "AVPlayer", "currentTime": current, "startTime": current, "timeListening": 0,
                "chapters": book["media"]["chapters"], "audioTracks": book["media"]["tracks"], "libraryItem": book,
            })
        m = re.match(r"^/api/items/([^/]+)/file/([^/]+)(/download)?$", path)
        if m:
            return self.send_bytes(AUDIO, "audio/wav")
        m = re.match(r"^/api/session/([^/]+)/(sync|close)$", path)
        if m and method == "POST":
            body = self.body()
            item_id = STATE["sessions"].get(m.group(1))
            if not item_id:
                return self.send_status(404)
            if "currentTime" in body:
                with LOCK:
                    STATE["progress"][item_id] = {"id": f"prog_{item_id}", "libraryItemId": item_id, "duration": 180,
                                                  "currentTime": body["currentTime"], "progress": body["currentTime"] / 180,
                                                  "isFinished": False, "lastUpdate": now_ms()}
            return self.send_status(200)
        if path in ("/api/session/local", "/api/session/local-all"):
            return self.send_status(200)
        m = re.match(r"^/api/me/progress/([^/]+)$", path)
        if m:
            if method == "PATCH":
                body = self.body()
                with LOCK:
                    entry = STATE["progress"].setdefault(m.group(1), {"id": f"prog_{m.group(1)}", "libraryItemId": m.group(1)})
                    entry.update(body)
                    entry["lastUpdate"] = now_ms()
                return self.send_status(200)
            return self.send_json(STATE["progress"].get(m.group(1), {}))
        m = re.match(r"^/api/me/item/([^/]+)/bookmark(?:/([^/]+))?$", path)
        if m:
            body = self.body()
            with LOCK:
                if method == "POST":
                    bookmark = {"libraryItemId": m.group(1), "title": body.get("title", ""), "time": body.get("time", 0), "createdAt": now_ms()}
                    STATE["bookmarks"].append(bookmark)
                    return self.send_json(bookmark)
                if method == "PATCH":
                    for bookmark in STATE["bookmarks"]:
                        if bookmark["libraryItemId"] == m.group(1) and bookmark["time"] == body.get("time"):
                            bookmark["title"] = body.get("title", bookmark["title"])
                    return self.send_status(200)
                if method == "DELETE":
                    time_value = float(m.group(2) or 0)
                    STATE["bookmarks"] = [b for b in STATE["bookmarks"]
                                          if not (b["libraryItemId"] == m.group(1) and float(b["time"]) == time_value)]
                    return self.send_status(200)
        return self.send_status(404, "Not found")


if __name__ == "__main__":
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print(f"Mock Audiobookshelf listening on {PORT}", flush=True)
    server.serve_forever()
