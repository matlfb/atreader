#!/usr/bin/env python3
"""Synchronise l'étagère : récupère tes données publiques et écrit un cache pour la Kindle.

Tourne sur le Mac (la Kindle n'a pas besoin de Wi-Fi). Ne demande aucun mot de passe :
tout ce qui est lu est public (ton PDS, l'API publique de BookHive, les couvertures).
Sortie : ./out/cache.lua + ./out/covers/<hiveId>.jpg, à copier dans koreader/shelfui/ sur la Kindle.

Usage : python3 sync.py <handle>      (ex. : python3 sync.py alice.bsky.social)
"""
import json, os, re, subprocess, sys, time, urllib.parse, urllib.request
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import articles
from datetime import datetime

if len(sys.argv) < 2:
    sys.exit("Usage : python3 sync.py <handle>   (ex. : alice.bsky.social)")
HANDLE = sys.argv[1].lstrip("@")
PDS = None  # résolu depuis le handle
BOOKHIVE = "https://bookhive.buzz"
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out")
COVERS = os.path.join(OUT, "covers")
AVATARS = os.path.join(OUT, "avatars")
UA = {"User-Agent": "shelfui-sync/0.1"}
MAX_ACTIVITY = 24
MAX_EVERYONE = 30
COVER_H = 420  # hauteur des couvertures enregistrées (px)


def resolve_pds(handle):
    """handle -> (did, url du PDS), via l'API publique Bluesky puis l'annuaire PLC."""
    r = get_json("https://public.api.bsky.app/xrpc/com.atproto.identity.resolveHandle?handle="
                 + urllib.parse.quote(handle))
    did = r["did"]
    doc = get_json("https://plc.directory/" + did) if did.startswith("did:plc:") else \
        get_json("https://" + did[len("did:web:"):] + "/.well-known/did.json")
    for svc in doc.get("service", []):
        if svc.get("id", "").endswith("#atproto_pds"):
            return did, svc["serviceEndpoint"].rstrip("/")
    sys.exit("PDS introuvable pour " + handle)


def get_json(url):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=25) as r:
        return json.load(r)


def get_bytes(url):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=40) as r:
        return r.read()


def iso_to_ts(s):
    try:
        return int(datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())
    except Exception:
        return 0


STATUS = {"reading": "reading", "finished": "read", "wantToRead": "toread", "abandoned": "read", "owned": "toread"}
VERB = {"reading": "a commencé", "finished": "a terminé", "wantToRead": "a ajouté à lire", "abandoned": "a abandonné"}


def short_status(s):
    return (s or "").split("#")[-1]


def clean_review(text, limit=240):
    t = re.sub(r"<[^>]+>", " ", text or "")
    t = re.sub(r"[*_`>#]+", "", t)
    t = re.sub(r"\s+", " ", t).strip()
    return t if len(t) <= limit else t[: limit - 1].rsplit(" ", 1)[0] + "…"


def stars_text(stars10):
    """BookHive note sur 10 -> « 4,5 »."""
    if stars10 is None:
        return None
    v = stars10 / 2
    return (str(int(v)) if v == int(v) else str(v).replace(".", ","))


_book_cache = {}


def hive_book(hive_id):
    if hive_id not in _book_cache:
        try:
            _book_cache[hive_id] = get_json(f"{BOOKHIVE}/xrpc/buzz.bookhive.getBook?id={hive_id}")
        except Exception as e:
            print(f"  ! getBook {hive_id}: {e}")
            _book_cache[hive_id] = {}
    return _book_cache[hive_id]


def fetch_cover(hive_id, url):
    dest = os.path.join(COVERS, f"{hive_id}.jpg")
    if os.path.exists(dest) and os.path.getsize(dest) > 1000:
        return True
    if not url:
        return False
    tmp = dest + ".src"
    try:
        with open(tmp, "wb") as f:
            f.write(get_bytes(url))
        subprocess.run(["sips", "--resampleHeight", str(COVER_H), "-s", "format", "jpeg",
                        "-s", "formatOptions", "70", tmp, "--out", dest],
                       check=True, capture_output=True)
        return True
    except Exception as e:
        print(f"  ! couverture {hive_id}: {e}")
        return False
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def fetch_avatars(dids):
    """Photos de profil Bluesky (publiques), recadrées en carré 96 px."""
    dids = sorted(set(dids))
    got = 0
    for i in range(0, len(dids), 25):
        q = "&".join("actors=" + urllib.parse.quote(d) for d in dids[i:i + 25])
        try:
            profiles = get_json("https://public.api.bsky.app/xrpc/app.bsky.actor.getProfiles?" + q).get("profiles", [])
        except Exception as e:
            print(f"  ! profils: {e}")
            continue
        for pr in profiles:
            url = pr.get("avatar")
            if not url:
                continue
            dest = os.path.join(AVATARS, pr["did"].replace(":", "_") + ".jpg")
            tmp = dest + ".src"
            try:
                with open(tmp, "wb") as f:
                    f.write(get_bytes(url))
                subprocess.run(["sips", "--resampleHeightWidthMax", "96", "-s", "format", "jpeg", tmp, "--out", dest],
                               check=True, capture_output=True)
                got += 1
            except Exception as e:
                print(f"  ! avatar {pr.get('handle')}: {e}")
            finally:
                if os.path.exists(tmp):
                    os.remove(tmp)
    return got


# --- sérialisation Lua --------------------------------------------------------
def lua(v, ind=0):
    pad = "  " * ind
    if v is None:
        return "nil"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v, ensure_ascii=False).replace("\\u2028", " ").replace("$", "$")  # chaînes JSON ~ Lua
    if isinstance(v, list):
        return "{\n" + "".join(f"{pad}  {lua(x, ind + 1)},\n" for x in v) + pad + "}"
    if isinstance(v, dict):
        return "{\n" + "".join(f"{pad}  [{json.dumps(k)}] = {lua(x, ind + 1)},\n" for k, x in v.items() if x is not None) + pad + "}"
    raise TypeError(type(v))


def main():
    os.makedirs(COVERS, exist_ok=True)
    os.makedirs(AVATARS, exist_ok=True)
    print(f"Synchronisation de {HANDLE}…")
    global PDS
    did, PDS = resolve_pds(HANDLE)

    # 1. Tes livres (PDS)
    books, cursor = [], None
    while True:
        q = {"repo": did, "collection": "buzz.bookhive.book", "limit": "100"}
        if cursor:
            q["cursor"] = cursor
        d = get_json(f"{PDS}/xrpc/com.atproto.repo.listRecords?" + urllib.parse.urlencode(q))
        books += [r["value"] for r in d.get("records", [])]
        cursor = d.get("cursor")
        if not cursor or not d.get("records"):
            break
    out_books = []
    for v in books:
        st = short_status(v.get("status"))
        prog = (v.get("bookProgress") or {}).get("percent")
        if st == "finished":
            prog = 100
        out_books.append({
            "hiveId": v.get("hiveId"), "title": v.get("title"), "author": v.get("authors"),
            "status": STATUS.get(st, "toread"), "progress": (prog or 0) / 100,
            "updated": iso_to_ts((v.get("bookProgress") or {}).get("updatedAt") or v.get("createdAt", "")),
            "stars": stars_text(v.get("stars")), "review": clean_review(v.get("review")) or None,
        })
    out_books.sort(key=lambda b: (b["status"] != "reading", -b["updated"]))
    print(f"  {len(out_books)} livres")

    # 2. Activité des abonnés (API publique BookHive)
    prof = get_json(f"{BOOKHIVE}/xrpc/buzz.bookhive.getProfile?did={did}")
    fa = sorted(prof.get("friendActivity", []), key=lambda x: x.get("createdAt", ""), reverse=True)[:MAX_ACTIVITY]
    activity = []
    for x in fa:
        st = short_status(x.get("status"))
        item = {
            "handle": "@" + x["userHandle"], "initials": x["userHandle"][:2].upper(),
            "verb": VERB.get(st, "a ajouté"), "book": x["title"], "hiveId": x["hiveId"],
            "ts": iso_to_ts(x.get("createdAt", "")),
        }
        if st == "finished":
            for rv in hive_book(x["hiveId"]).get("reviews", []):
                if rv.get("did") == x["userDid"]:
                    item["rating"] = stars_text(rv.get("stars"))
                    item["review"] = clean_review(rv.get("review")) or None
                    break
        activity.append(item)
    print(f"  {len(activity)} activités d'abonnés")

    # 2 bis. Activité de tout le monde (flux public BookHive, notes et critiques incluses)
    feed = get_json(f"{BOOKHIVE}/xrpc/buzz.bookhive.getFeed?tab=all&limit={MAX_EVERYONE}").get("activities", [])
    feed = [x for x in feed if x.get("hiveId")][:MAX_EVERYONE]
    everyone = []
    for x in feed:
        st = short_status(x.get("status"))
        item = {
            "handle": "@" + x["userHandle"], "initials": x["userHandle"][:2].upper(),
            "verb": VERB.get(st, "a ajouté"), "book": x["title"], "hiveId": x["hiveId"],
            "ts": iso_to_ts(x.get("createdAt", "")),
        }
        if st == "finished" and x.get("stars"):
            item["rating"] = stars_text(x["stars"])
        if st == "finished" and x.get("review"):
            item["review"] = clean_review(x["review"]) or None
        everyone.append(item)
    print(f"  {len(everyone)} activités publiques")

    # 3. Couvertures
    urls = {}
    for b in books:
        c = b.get("cover")
        urls[b["hiveId"]] = c if isinstance(c, str) else hive_book(b["hiveId"]).get("book", {}).get("cover")
    for x in fa + feed:
        urls[x["hiveId"]] = x.get("cover")
    got = sum(1 for hid, u in urls.items() if hid and fetch_cover(hid, u))
    print(f"  {got}/{len(urls)} couvertures")

    n_av = fetch_avatars(x["userDid"] for x in fa)
    print(f"  {n_av} photos de profil")
    for item, x in zip(activity, fa):
        item["did"] = x["userDid"]

    # 4. Articles : abonnements RSS + documents standard.site recommandés ou lus
    def records(collection):
        try:
            q = urllib.parse.urlencode({"repo": did, "collection": collection, "limit": "100"})
            return [r["value"] for r in get_json(f"{PDS}/xrpc/com.atproto.repo.listRecords?{q}").get("records", [])]
        except Exception as e:
            print(f"  ! {collection}: {e}")
            return []
    feeds = records("app.skyreader.feed.subscription")
    subjects = [r["subject"] for c in ("pub.leaflet.interactions.recommend", "app.standard-reader.read")
                for r in records(c) if r.get("subject", "").startswith("at://")]
    print(f"  {len(feeds)} flux RSS, {len(subjects)} documents standard.site")
    arts = articles.build(feeds, subjects, os.path.join(OUT, "articles"), int(time.time()))
    print(f"  {len(arts)} articles")

    cache = {"generated": int(time.time()), "handle": HANDLE, "books": out_books,
             "activity": activity, "everyone": everyone, "articles": arts}
    with open(os.path.join(OUT, "cache.lua"), "w", encoding="utf-8") as f:
        f.write("-- Généré par sync.py, ne pas modifier à la main.\nreturn " + lua(cache) + "\n")
    print(f"Écrit : {OUT}/cache.lua")


if __name__ == "__main__":
    main()
