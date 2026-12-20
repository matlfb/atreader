#!/usr/bin/env python3
"""Publie tes surlignages KOReader sur ton compte atproto, comme cartes Semble (network.cosmik.card, type NOTE).

Tourne sur l'ordinateur, Kindle branchée en USB. Par défaut : APERÇU, rien n'est envoyé.
    python3 annotations.py <handle>            # affiche ce qui serait publié
    python3 annotations.py <handle> --send     # publie après confirmation

Le mot de passe d'application est demandé dans le terminal (jamais stocké, jamais en argument).
Chaque surlignage est publié UNE seule fois (état dans ~/.atreader/annotations_sent.json).
ATTENTION : les cartes sont PUBLIQUES sur ton PDS, y compris les passages cités.
"""
import argparse, getpass, hashlib, json, os, re, sys, unicodedata, urllib.parse, urllib.request
from datetime import datetime, timezone

STATE = os.path.expanduser("~/.atreader/annotations_sent.json")
UA = {"User-Agent": "atreader-annotations/0.1"}
MAX_TEXT = 9500


# --- lecture des fichiers Lua de KOReader (tables simples : ["clé"] = valeur) -----------------
def parse_lua(src):
    i = [src.index("return") + 6]

    def ws():
        while True:
            while i[0] < len(src) and src[i[0]] in " \t\r\n,;":
                i[0] += 1
            if src.startswith("--", i[0]):
                while i[0] < len(src) and src[i[0]] != "\n":
                    i[0] += 1
            else:
                return

    def string():
        q = src[i[0]]
        i[0] += 1
        out = []
        while src[i[0]] != q:
            c = src[i[0]]
            if c == "\\":
                i[0] += 1
                c = src[i[0]]
                if c.isdigit():
                    j = i[0]
                    while j < len(src) and src[j].isdigit() and j - i[0] < 3:
                        j += 1
                    out.append(chr(int(src[i[0]:j])))
                    i[0] = j
                    continue
                out.append({"n": "\n", "t": "\t", "r": "\r", "\n": "\n"}.get(c, c))
            else:
                out.append(c)
            i[0] += 1
        i[0] += 1
        return "".join(out)

    def value():
        ws()
        c = src[i[0]]
        if c == "{":
            return table()
        if c in "\"'":
            return string()
        m = re.compile(r"-?[0-9.]+(?:[eE][-+]?\d+)?|true|false|nil").match(src, i[0])
        if not m:
            raise ValueError("Lua inattendu près de : " + src[i[0]:i[0] + 30])
        i[0] = m.end()
        t = m.group(0)
        return {"true": True, "false": False, "nil": None}.get(t, float(t) if re.search(r"[.eE]", t) else int(t))

    def table():
        i[0] += 1
        d, n = {}, 0
        while True:
            ws()
            if src[i[0]] == "}":
                i[0] += 1
                return d
            if src[i[0]] == "[":
                i[0] += 1
                ws()
                k = value()
                ws()
                i[0] += 1  # ]
                ws()
                i[0] += 1  # =
                d[k] = value()
            else:
                m = re.compile(r"([A-Za-z_]\w*)\s*=").match(src, i[0])
                if m:
                    i[0] = m.end()
                    d[m.group(1)] = value()
                else:
                    n += 1
                    d[n] = value()

    return value()


def norm(s):
    s = unicodedata.normalize("NFD", s or "").lower()
    return re.sub(r"[^a-z0-9]+", " ", "".join(c for c in s if not unicodedata.combining(c))).strip()


def find_sidecars(root):
    for base in (os.path.join(root, "documents"), os.path.join(root, "koreader", "docsettings")):
        for dp, dns, fns in os.walk(base):
            if "shelfui" in dp:
                continue
            for fn in fns:
                if fn.startswith("metadata.") and fn.endswith(".lua"):
                    yield os.path.join(dp, fn)


def load_books(root):
    p = os.path.join(root, "koreader", "shelfui", "cache.lua")
    try:
        return parse_lua(open(p, encoding="utf-8").read()).get("books", {})
    except Exception:
        return {}


def collect(root):
    books = load_books(root)
    by_title = {norm(b.get("title")): b for b in books.values() if isinstance(b, dict)}
    items = []
    for path in find_sidecars(root):
        try:
            meta = parse_lua(open(path, encoding="utf-8").read())
        except Exception as e:
            print(f"  ! illisible : {path} ({e})", file=sys.stderr)
            continue
        props = meta.get("doc_props") or {}
        title = props.get("title") or os.path.basename(os.path.dirname(path)).rsplit(".sdr", 1)[0]
        author = (props.get("authors") or "").replace("\n", ", ")
        hive = by_title.get(norm(title))
        for a in (meta.get("annotations") or {}).values():
            quote, note = (a.get("text") or "").strip(), (a.get("note") or "").strip()
            if not quote and not note:
                continue
            items.append({"title": title, "author": author, "quote": quote, "note": note,
                          "chapter": a.get("chapter"), "page": a.get("pageno") or a.get("page"),
                          "datetime": a.get("datetime"),
                          "url": f"https://bookhive.buzz/books/{hive['hiveId']}" if hive else None})
    return items


def key_of(it):
    return hashlib.sha1("|".join([it["title"], it["datetime"] or "", it["quote"], it["note"]]).encode()).hexdigest()


def card_text(it):
    parts = []
    if it["quote"]:
        parts.append("« " + it["quote"] + " »")
    if it["note"]:
        parts.append(it["note"])
    where = [it["title"] + (f" — {it['author']}" if it["author"] else "")]
    if it["chapter"]:
        where.append(str(it["chapter"]))
    if it["page"]:
        where.append(f"p. {it['page']}")
    parts.append("— " + " · ".join(where))
    t = "\n\n".join(parts)
    return t if len(t) <= MAX_TEXT else t[:MAX_TEXT - 1] + "…"


def card_record(it):
    created = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    if it["datetime"]:
        try:
            created = datetime.strptime(it["datetime"], "%Y-%m-%d %H:%M:%S").astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        except ValueError:
            pass
    rec = {"$type": "network.cosmik.card", "type": "NOTE",
           "content": {"$type": "network.cosmik.card#noteContent", "text": card_text(it)},
           "createdAt": created}
    if it["url"]:
        rec["url"] = it["url"]
    return rec


# --- réseau --------------------------------------------------------------------------------
def http_json(url, body=None, token=None):
    h = dict(UA)
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        h["Content-Type"] = "application/json"
    if token:
        h["Authorization"] = "Bearer " + token
    with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=h), timeout=30) as r:
        return json.load(r)


def resolve_pds(handle):
    did = http_json("https://public.api.bsky.app/xrpc/com.atproto.identity.resolveHandle?handle=" + urllib.parse.quote(handle))["did"]
    doc = http_json("https://plc.directory/" + did) if did.startswith("did:plc:") else \
        http_json("https://" + did[len("did:web:"):] + "/.well-known/did.json")
    for s in doc.get("service", []):
        if s.get("id", "").endswith("#atproto_pds"):
            return did, s["serviceEndpoint"].rstrip("/")
    sys.exit("PDS introuvable pour " + handle)


def load_state():
    try:
        return set(json.load(open(STATE)))
    except Exception:
        return set()


def save_state(s):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    json.dump(sorted(s), open(STATE, "w"))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("handle")
    ap.add_argument("--kindle", default="/Volumes/Kindle", help="point de montage de la liseuse")
    ap.add_argument("--send", action="store_true", help="publier (sinon : aperçu seulement)")
    a = ap.parse_args(argv)
    handle = a.handle.lstrip("@")
    if not os.path.isdir(a.kindle):
        sys.exit(f"Liseuse introuvable : {a.kindle} (branche-la en USB)")
    sent = load_state()
    todo = [it for it in collect(a.kindle) if key_of(it) not in sent]
    if not todo:
        print("Aucun nouveau surlignage à publier.")
        return 0
    print(f"{len(todo)} surlignage(s) à publier sur le compte {handle} (PUBLIC) :\n")
    for n, it in enumerate(todo, 1):
        print(f"--- {n}. {it['title']}" + ("" if it["url"] else "  [livre absent de BookHive : sans lien]"))
        print(card_text(it) + "\n")
    if not a.send:
        print("Aperçu seulement : rien n'a été envoyé. Ajoute --send pour publier.")
        return 0
    if input(f"Publier ces {len(todo)} carte(s) sur ton compte ? Tape « publier » pour confirmer : ").strip().lower() != "publier":
        print("Annulé, rien n'a été envoyé.")
        return 0
    did, pds = resolve_pds(handle)
    pw = getpass.getpass("Mot de passe d'application (saisie masquée) : ")
    sess = http_json(pds + "/xrpc/com.atproto.server.createSession", {"identifier": handle, "password": pw})
    ok = 0
    for it in todo:
        try:
            http_json(pds + "/xrpc/com.atproto.repo.createRecord",
                      {"repo": sess["did"], "collection": "network.cosmik.card", "record": card_record(it)}, sess["accessJwt"])
            sent.add(key_of(it))
            save_state(sent)
            ok += 1
        except Exception as e:
            print(f"  ! échec : {it['title']} ({e})", file=sys.stderr)
    print(f"{ok}/{len(todo)} carte(s) publiée(s).")
    return 0 if ok == len(todo) else 1


if __name__ == "__main__":
    sys.exit(main())
