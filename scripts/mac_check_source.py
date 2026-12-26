#!/usr/bin/env python3
"""A web-novel site of made-up books for `mac_check.sh`, so the checks of online books need no real site.

Writes the site and the 來源配置 that read it (`sources.json`) into a folder, then serves it:
two sources with the same novel, one of them with a chapter that is not there, and a comic.

Usage: mac_check_source.py <folder> [port]
"""
import http.server
import json
import pathlib
import struct
import sys
import zlib

folder = pathlib.Path(sys.argv[1])
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8123
# Not 127.0.0.1: a source may not name a private address (`BookSourceFetcher`).
host = f"http://localhost:{port}"


def write(path, value):
    file = folder / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")


def picture(path, width, height, colour):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(
        b"\0" + bytes(v for x in range(width) for v in (c if (x // 80 + y // 80) % 2 else min(255, c + 30) for c in colour))
        for y in range(height))
    file = folder / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def paragraph(chapter, number):
    return (f"第{chapter}夜的第{number}個時辰，守燈人在石階上緊了發條，又在本子上寫下：今夜燈火未曾熄滅，海面風浪不大，"
            "遠處有三艘船經過，最後一艘在天亮以前回到了港口。")


def book(site, name, author, kind, colour, chapters, content):
    base = f"{site}/{kind}"
    picture(f"{base}.png", 300, 400, colour)
    listed = []
    for number in range(1, chapters + 1):
        listed.append({"title": f"第{number}章　夜航", "url": f"{host}/{base}/{number}.json"})
        text = content(number)
        if text is not None:
            write(f"{base}/{number}.json", {"content": text})
    info = {"name": name, "author": author, "cover": f"{host}/{base}.png", "intro": f"{name}的簡介。" * 12,
            "kind": "航海,日常", "last": listed[-1]["title"], "url": f"{host}/{base}.json", "toc": f"{host}/{base}.toc.json"}
    write(f"{base}.json", info)
    write(f"{base}.toc.json", {"chapters": listed})
    return info


def source(name, site, books, kind):
    write(f"{site}/search.json", {"books": books})
    return {
        "bookSourceName": name, "bookSourceUrl": f"{host}/{site}", "bookSourceType": kind, "enabled": True,
        "enabledExplore": True, "bookSourceGroup": "檢查", "searchUrl": f"{host}/{site}/search.json?q={{{{key}}}}",
        "exploreUrl": f"全部::{host}/{site}/search.json",
        "ruleSearch": (rules := {"bookList": "$.books", "name": "$.name", "author": "$.author", "coverUrl": "$.cover",
                                 "intro": "$.intro", "kind": "$.kind", "lastChapter": "$.last", "bookUrl": "$.url"}),
        "ruleExplore": rules,
        "ruleBookInfo": {"name": "$.name", "author": "$.author", "coverUrl": "$.cover", "intro": "$.intro",
                         "kind": "$.kind", "lastChapter": "$.last", "tocUrl": "$.toc"},
        "ruleToc": {"chapterList": "$.chapters", "chapterName": "$.title", "chapterUrl": "$.url"},
        "ruleContent": {"content": "$.content"},
    }


def text(number):
    return "\n".join(paragraph(number, n) for n in range(1, 25))


def pages(number):
    names = []
    for page in range(1, 5):
        name = f"pages/{number}-{page}.png"
        if not (folder / name).exists():
            picture(name, 720, 1080, (60 + 30 * page, 90, 200 - 25 * number))
        names.append(f'<img src="{host}/{name}">')
    return "\n".join(names)


harbour = [book("harbour", "守燈人夜話", "林港", "novel", (40, 80, 140), 30, text),
           book("harbour", "燈塔下的貓", "周汐", "cat", (150, 90, 60), 12, text)]
island = [book("island", "守燈人夜話", "林港", "novel", (30, 110, 100), 28, lambda n: None if n == 2 else text(n))]
comic = [book("comic", "霧港漫畫", "沈舟", "comic", (120, 60, 110), 3, pages)]
write("sources.json", [source("港口書屋", "harbour", harbour, 0), source("離島文庫", "island", island, 0),
                       source("霧港漫畫站", "comic", comic, 2)])


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *arguments):
        super().__init__(*arguments, directory=str(folder))

    def log_message(self, *arguments):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
