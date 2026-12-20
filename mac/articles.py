"""Articles de l'étagère, lus depuis le PDS (lecture seule, rien n'est écrit).

Sources :
 - tes abonnements RSS (app.skyreader.feed.subscription), sans podcasts ni vidéos ;
 - les documents standard.site que tu as recommandés ou lus (pckt, leaflet, offprint).
"""
import hashlib, html, json, os, re, subprocess, urllib.parse, urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from html.parser import HTMLParser
from email.utils import parsedate_to_datetime

UA = {"User-Agent": "Mozilla/5.0 (compatible; shelfui-sync/0.1)"}
MAX_PER_FEED = 3
MAX_AGE_DAYS = 45
MAX_ARTICLES = 40
THUMB_W = 240  # largeur des vignettes enregistrées (px)

NS = {
    "atom": "http://www.w3.org/2005/Atom", "media": "http://search.yahoo.com/mrss/",
    "content": "http://purl.org/rss/1.0/modules/content/", "dc": "http://purl.org/dc/elements/1.1/",
    "itunes": "http://www.itunes.com/dtds/podcast-1.0.dtd",
}


def fetch(url, timeout=20):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=timeout) as r:
        return r.read()


def strip_html(s, limit=None):
    s = re.sub(r"(?is)<(script|style).*?</\1>", " ", s or "")
    s = re.sub(r"<[^>]+>", " ", s)
    s = re.sub(r"\s+", " ", html.unescape(s)).strip()
    if limit and len(s) > limit:
        s = s[:limit].rsplit(" ", 1)[0].rstrip(" ,;:.") + "…"
    return s


def to_ts(s):
    if not s:
        return 0
    s = s.strip()
    try:
        return int(datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())
    except Exception:
        pass
    try:
        d = parsedate_to_datetime(s)
        if d.tzinfo is None:
            d = d.replace(tzinfo=timezone.utc)
        return int(d.timestamp())
    except Exception:
        return 0


def text(el, path):
    x = el.find(path, NS)
    return (x.text or "").strip() if x is not None and x.text else ""


def parse_feed(data):
    """Renvoie (titre du flux, est_podcast_ou_video, [articles])."""
    root = ET.fromstring(data)
    items, podcast = [], False
    if root.tag.endswith("rss") or root.tag.endswith("RDF"):
        ch = root.find("channel") if root.find("channel") is not None else root
        title = text(ch, "title")
        for it in ch.findall("item"):
            enc = it.find("enclosure")
            if enc is not None and (enc.get("type") or "").startswith(("audio", "video")):
                podcast = True
            body = text(it, "content:encoded") or text(it, "description")
            thumb = None
            for tag in ("media:thumbnail", "media:content"):
                m = it.find(tag, NS)
                if m is not None and m.get("url") and (m.get("medium") in (None, "image") or tag.endswith("thumbnail")):
                    thumb = m.get("url"); break
            if not thumb and enc is not None and (enc.get("type") or "").startswith("image"):
                thumb = enc.get("url")
            if not thumb:
                m = re.search(r'<img[^>]+src=["\']([^"\']+)', body)
                thumb = m.group(1) if m else None
            items.append({"title": text(it, "title"), "url": text(it, "link"),
                          "ts": to_ts(text(it, "pubDate") or text(it, "dc:date")),
                          "body": body, "thumb": thumb})
    else:  # Atom
        title = text(root, "atom:title")
        for it in root.findall("atom:entry", NS):
            link = ""
            for l in it.findall("atom:link", NS):
                if l.get("rel") in (None, "alternate"):
                    link = l.get("href") or link
            body = text(it, "atom:content") or text(it, "atom:summary")
            thumb = None
            m = it.find("media:thumbnail", NS)
            if m is None:
                m = it.find("media:group/media:thumbnail", NS)
            if m is not None:
                thumb = m.get("url")
            if not thumb:
                mm = re.search(r'<img[^>]+src=["\']([^"\']+)', body)
                thumb = mm.group(1) if mm else None
            items.append({"title": text(it, "atom:title"), "url": link,
                          "ts": to_ts(text(it, "atom:published") or text(it, "atom:updated")),
                          "body": body, "thumb": thumb})
    return title, podcast, items


def minutes(body):
    n = len(strip_html(body).split())
    return max(1, round(n / 220)) if n > 80 else None


def save_thumb(url, out_dir, base=None):
    if not url:
        return None
    name = hashlib.sha1(url.encode()).hexdigest()[:16] + ".jpg"
    dest = os.path.join(out_dir, name)
    if os.path.exists(dest) and os.path.getsize(dest) > 500:
        return name
    tmp = dest + ".src"
    try:
        if base:
            url = urllib.parse.urljoin(base, url)
        with open(tmp, "wb") as f:
            f.write(fetch(url, 25))
        subprocess.run(["sips", "--resampleWidth", str(THUMB_W), "-s", "format", "jpeg",
                        "-s", "formatOptions", "65", tmp, "--out", dest], check=True, capture_output=True)
        return name
    except Exception:
        return None
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def classify(url):
    h = urllib.parse.urlparse(url or "").netloc.lower()
    if "leaflet" in h:
        return "leaflet"
    if "pckt" in h:
        return "pckt"
    if "offprint" in h:
        return "offprint"
    return None


def pds_of(did):
    d = json.loads(fetch("https://plc.directory/" + did))
    for s in d.get("service", []):
        if s["id"] == "#atproto_pds":
            return s["serviceEndpoint"]


def get_record(at_uri):
    did, col, rk = at_uri[5:].split("/")
    base = pds_of(did)
    q = urllib.parse.urlencode({"repo": did, "collection": col, "rkey": rk})
    return did, base, json.loads(fetch(f"{base}/xrpc/com.atproto.repo.getRecord?{q}"))["value"]


def standard_documents(subjects, out_dir):
    out = []
    for at in subjects:
        try:
            did, base, doc = get_record(at)
            site = doc.get("site", "")
            pub_name, source, root = "", None, ""
            if site.startswith("at://"):
                _, _, pub = get_record(site)
                pub_name, root = pub.get("name", ""), pub.get("url", "")
            else:
                root = site
            source = classify(root) or classify(site) or "leaflet"
            url = (root.rstrip("/") + doc.get("path", "")) if root.startswith("http") else None
            thumb = None
            cov = (doc.get("coverImage") or {}).get("ref", {}).get("$link")
            if cov:
                thumb = f"{base}/xrpc/com.atproto.sync.getBlob?did={did}&cid={cov}"
            out.append({"source": source, "pub": pub_name or urllib.parse.urlparse(root).netloc or "standard.site",
                        "title": doc.get("title", ""), "excerpt": strip_html(doc.get("description", ""), 150),
                        "ts": to_ts(doc.get("publishedAt")), "url": url, "thumb": thumb})
        except Exception as e:
            print(f"  ! document {at}: {str(e)[:70]}")
    return out


def rss_articles(feeds, now):
    out = []
    for f in feeds:
        url = f["feedUrl"]
        if "youtube.com" in url or "youtu.be" in url:
            continue
        try:
            title, podcast, items = parse_feed(fetch(url, 15))
        except Exception as e:
            print(f"  ! flux {url[:60]}: {str(e)[:50]}")
            continue
        if podcast:
            continue
        pub = f.get("title") or title or urllib.parse.urlparse(url).netloc
        kept = 0
        for it in sorted(items, key=lambda x: -x["ts"]):
            if kept >= MAX_PER_FEED or not it["title"]:
                break
            if it["ts"] and now - it["ts"] > MAX_AGE_DAYS * 86400:
                break
            kept += 1
            out.append({"source": "rss", "pub": pub, "title": strip_html(it["title"], 140),
                        "excerpt": strip_html(it["body"], 150), "ts": it["ts"], "url": it["url"],
                        "minutes": minutes(it["body"]), "body": it["body"], "thumb": it["thumb"], "base": it["url"] or url})
    return out


CSS = """<style>
body { margin: 0; padding: 46px 0 0 0; text-align: left; }
h1 { font-size: 1.5em; margin: 0 0 0.3em 0; text-align: left; text-indent: 0; }
h2 { font-size: 1.25em; margin: 1.1em 0 0.4em 0; text-align: left; text-indent: 0; }
h3, h4 { font-size: 1.1em; margin: 1em 0 0.35em 0; text-align: left; text-indent: 0; }
p { margin: 0 0 0.75em 0; text-indent: 0; text-align: left; }
ul, ol { margin: 0 0 0.75em 0; padding: 0 0 0 1.2em; }
li { margin: 0 0 0.3em 0; text-indent: 0; }
blockquote { margin: 0.6em 0 0.9em 0.8em; padding: 0; text-indent: 0; }
pre, code { text-indent: 0; }
img { display: block; margin: 0.6em auto; max-width: 100%; }
div { margin: 0; padding: 0; }
</style>"""

KEEP = {"p": "p", "h1": "h2", "h2": "h2", "h3": "h3", "h4": "h4", "h5": "h4", "h6": "h4", "blockquote": "blockquote",
        "ul": "ul", "ol": "ol", "li": "li", "em": "em", "i": "em", "strong": "strong", "b": "strong",
        "pre": "pre", "code": "code", "br": "br", "figure": "div", "figcaption": "p"}
SKIP = {"script", "style", "nav", "footer", "aside", "form", "svg", "iframe", "noscript", "button"}


class Clean(HTMLParser):
    """Garde le texte et la structure (titres, paragraphes, listes) ; ni images, ni scripts."""
    def __init__(self, base=""):
        super().__init__(convert_charrefs=True)
        self.out, self.skip, self.stack, self.base = [], 0, [], base
        self.implicit = False   # paragraphe ouvert pour du texte « libre »

    def _open_implicit(self):
        self.out.append("<p>")
        self.stack.append("p")
        self.implicit = True

    def _close_implicit(self):
        if self.implicit and self.stack == ["p"]:
            self.stack.pop()
            self.out.append("</p>")
        self.implicit = False

    def handle_starttag(self, tag, attrs):
        if tag == "img" and not self.skip:
            a = dict(attrs)
            src = a.get("data-src") or a.get("data-lazy-src") or a.get("src") or ""
            if not src and a.get("srcset"):
                src = a["srcset"].split(",")[0].split()[0]
            try:
                small = int(re.sub(r"\D", "", a.get("width") or "999") or 999) < 60
            except ValueError:
                small = False
            if src and not src.startswith("data:") and not small:
                self.out.append('<img src="' + html.escape(urllib.parse.urljoin(self.base, src), quote=True) + '"/>')
            return
        if tag in SKIP:
            self.skip += 1
        elif not self.skip and tag in KEEP:
            t = KEEP[tag]
            if t in ("em", "strong", "code", "br"):
                if not self.stack:
                    self._open_implicit()
            else:
                self._close_implicit()
            self.out.append(f"<{t}>")
            if t != "br":
                self.stack.append(t)

    def handle_endtag(self, tag):
        if tag in SKIP:
            self.skip = max(0, self.skip - 1)
        elif not self.skip and tag in KEEP and KEEP[tag] != "br":
            t = KEEP[tag]
            if t in self.stack:
                while self.stack:
                    x = self.stack.pop()
                    self.out.append(f"</{x}>")
                    if x == t:
                        break

    def handle_data(self, data):
        if not self.skip and data.strip():
            if not self.stack:
                self._open_implicit()
            self.out.append(html.escape(data))
        elif not self.skip and self.out and data:
            self.out.append(" ")

    def result(self):
        self._close_implicit()
        while self.stack:
            self.out.append(f"</{self.stack.pop()}>")
        return "".join(self.out)


def clean_html(fragment, base=""):
    c = Clean(base)
    try:
        c.feed(fragment or "")
    except Exception:
        pass
    out = c.result()
    out = re.sub(r"<(em|strong|code)>\s*</\1>", "", out)
    # listes de navigation / partage : toutes les entrées sont très courtes
    def drop_menu(m):
        items = re.findall(r"(?is)<li>(.*?)</li>", m.group(0))
        if items and all(len(strip_html(i)) < 30 for i in items):
            return ""
        return m.group(0)
    out = re.sub(r"(?is)<(ul|ol)>.*?</\1>", drop_menu, out)
    out = re.sub(r"<p>\s*(Publié le|Par|Partager|Lire aussi|Suivre)\s*:?\s*</p>", "", out)
    out = re.sub(r"(<p>\s*</p>)+", "", out)
    if "<p>" not in out and "<li>" not in out and out.strip():
        out = "<p>" + out + "</p>"
    return out


def extract_main(page, base=""):
    """Cherche le corps de l'article dans une page web : <article>, sinon <main>, sinon la page."""
    for tag in ("article", "main"):
        m = re.search(rf"(?is)<{tag}[\s>].*?</{tag}>", page)
        if m and len(strip_html(m.group(0))) > 400:
            return clean_html(m.group(0), base)
    m = re.search(r"(?is)<body.*?</body>", page)
    return clean_html(m.group(0) if m else page, base)


def text_len(h):
    return len(strip_html(h))


MAX_IMAGES = 8
IMG_W = 560  # largeur des images enregistrées (px)


def localize_images(h, out_dir):
    """Télécharge les images (réduites) dans articles/img/ et remplace leurs adresses par des chemins relatifs."""
    img_dir = os.path.join(out_dir, "img")
    os.makedirs(img_dir, exist_ok=True)
    count = [0]

    def sub(m):
        url = html.unescape(m.group(1))
        if count[0] >= MAX_IMAGES:
            return ""
        name = hashlib.sha1(url.encode()).hexdigest()[:16] + ".jpg"
        dest = os.path.join(img_dir, name)
        if not (os.path.exists(dest) and os.path.getsize(dest) > 500):
            tmp = dest + ".src"
            try:
                with open(tmp, "wb") as fh:
                    fh.write(fetch(url, 20))
                if os.path.getsize(tmp) < 3000:       # pixel de suivi, icône…
                    return ""
                subprocess.run(["sips", "--resampleWidth", str(IMG_W), "-s", "format", "jpeg",
                                "-s", "formatOptions", "55", tmp, "--out", dest], check=True, capture_output=True)
            except Exception:
                return ""
            finally:
                if os.path.exists(tmp):
                    os.remove(tmp)
        count[0] += 1
        return f'<p><img src="img/{name}"/></p>'

    return re.sub(r'<img src="([^"]+)"/>', sub, h)


def write_article(a, body_html, out_dir):
    h = clean_html(body_html, a.get("url") or "")
    if text_len(h) < 1500 and a.get("url", "").startswith("http"):
        try:
            full = extract_main(fetch(a["url"], 20).decode("utf-8", "replace"), a["url"])
            if text_len(full) > text_len(h):
                h = full
        except Exception:
            pass
    h = localize_images(h, out_dir)
    # le titre revient souvent dans le corps : on retire la répétition
    t = re.escape(html.escape(a["title"]))
    h = re.sub(rf"(?is)<h[1-4]>\s*{t}\s*</h[1-4]>", "", h, count=1)
    short = text_len(h) < 700
    if not h.strip():
        h = "<p>" + html.escape(a.get("excerpt", "")) + "</p>"
    a["short"] = short
    if short:
        h += ("<p><em>Texte complet indisponible hors ligne : la page de l'article est payante ou protégée. "
              "Seul le résumé du flux est enregistré.</em></p>")
    date = datetime.fromtimestamp(a["ts"]).strftime("%d/%m/%Y") if a.get("ts") else ""
    head = (f"<h1>{html.escape(a['title'])}</h1><p><em>{html.escape(a['pub'])}"
            f"{' · ' + date if date else ''}</em></p>")
    foot = f"<p><em>{html.escape(a['url'])}</em></p>" if a.get("url") else ""
    name = hashlib.sha1((a.get("url") or a["title"]).encode()).hexdigest()[:16] + ".html"
    with open(os.path.join(out_dir, name), "w", encoding="utf-8") as f:
        f.write('<!DOCTYPE html><html><head><meta charset="utf-8"><title>'
                + html.escape(a["title"]) + "</title>" + CSS + "</head><body>" + head + h + foot + "</body></html>")
    return name


def build(feeds, subjects, out_dir, now):
    os.makedirs(out_dir, exist_ok=True)
    docs = standard_documents(subjects, out_dir)          # tes lectures standard.site : toujours gardées
    rss = rss_articles(feeds, now)
    rss.sort(key=lambda a: -a["ts"])
    for a in docs:
        a["thumb"] = save_thumb(a.pop("thumb", None), out_dir, a.pop("base", None))
        a["file"] = write_article(a, a.pop("body", "") or a.get("excerpt", ""), out_dir)
    kept, skipped = [], 0
    for a in rss:
        if len(kept) >= MAX_ARTICLES - len(docs):
            break
        a["file"] = write_article(a, a.get("body", "") or a.get("excerpt", ""), out_dir)
        if a.pop("short", False):          # page payante ou protégée : on ne l'affiche pas
            os.remove(os.path.join(out_dir, a["file"]))
            skipped += 1
            continue
        a.pop("body", None)
        a["thumb"] = save_thumb(a.pop("thumb", None), out_dir, a.pop("base", None))
        kept.append(a)
    for a in docs:
        a.pop("short", None)
    print(f"  {skipped} articles payants ou protégés écartés")
    arts = docs + kept
    arts.sort(key=lambda a: -a["ts"])
    return arts
