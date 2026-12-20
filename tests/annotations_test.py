"""Test hors ligne de mac/annotations.py avec une fausse liseuse et un faux serveur."""
import os, sys, tempfile, io, json
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "mac"))
import annotations as A

tmp = tempfile.mkdtemp()
sdr = os.path.join(tmp, "documents", "Downloads", "Livre.sdr"); os.makedirs(sdr)
os.makedirs(os.path.join(tmp, "koreader", "shelfui"))
open(os.path.join(tmp, "koreader", "shelfui", "cache.lua"), "w").write(
    'return {\n  ["books"] = {\n    {\n      ["hiveId"] = "bk_TEST",\n      ["title"] = "Faites mieux !",\n    },\n  },\n}\n')
open(os.path.join(sdr, "metadata.epub.lua"), "w").write('''-- we can read Lua syntax here!
return {
    ["annotations"] = {
        [1] = {
            ["chapter"] = "Chapitre \\"1\\"",
            ["datetime"] = "2026-12-20 10:00:00",
            ["drawer"] = "lighten",
            ["note"] = "à relire",
            ["pageno"] = 112,
            ["text"] = "Une phrase\\nsurlignée.",
        },
        [2] = { ["datetime"] = "2026-12-20 10:05:00", ["pageno"] = 5 },
    },
    ["doc_props"] = {
        ["authors"] = "Jean-Luc Mélenchon",
        ["title"] = "Faites mieux !",
    },
}
''')
items = A.collect(tmp)
assert len(items) == 1, items
it = items[0]
assert it["quote"] == "Une phrase\nsurlignée." and it["note"] == "à relire" and it["page"] == 112
assert it["url"] == "https://bookhive.buzz/books/bk_TEST"
rec = A.card_record(it)
assert rec["type"] == "NOTE" and rec["$type"] == "network.cosmik.card" and rec["url"].endswith("bk_TEST")
assert rec["content"]["text"].startswith("« Une phrase") and "p. 112" in rec["content"]["text"]
A.STATE = os.path.join(tmp, "state.json")
calls = []
def fake(url, body=None, token=None):
    calls.append((url, body)); return {"did": "did:plc:x", "accessJwt": "t"}
A.http_json = fake; A.resolve_pds = lambda h: ("did:plc:x", "https://pds.example.com")
# aperçu : aucun appel réseau
assert A.main(["alice.example.com", "--kindle", tmp]) == 0 and not calls, "l'aperçu n'envoie rien"
# refus de confirmer : rien n'est envoyé
sys.stdin = io.StringIO("non\n")
assert A.main(["alice.example.com", "--kindle", tmp, "--send"]) == 0 and not calls
# confirmation : une carte publiée, une seule fois
sys.stdin = io.StringIO("publier\n"); A.getpass.getpass = lambda p: "pw"
assert A.main(["alice.example.com", "--kindle", tmp, "--send"]) == 0
creates = [c for c in calls if c[0].endswith("createRecord")]
assert len(creates) == 1 and creates[0][1]["collection"] == "network.cosmik.card"
calls.clear()
assert A.main(["alice.example.com", "--kindle", tmp, "--send"]) == 0 and not calls, "pas de doublon"
print("ANNOTATIONS OK")
