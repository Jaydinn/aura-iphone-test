"""Put a local song list into the app GitHub built: add-songs.py <built.ipa> <songs.json> <out.ipa>"""
import json, sys, zipfile

src, songs, out = sys.argv[1:4]
with open(songs, encoding="utf-8") as f:
    data = json.load(f)
assert data and all({"id", "title", "artist", "seconds"} <= set(s) for s in data), "song list is empty or incomplete"
name = "Payload/AuraTest.app/songs.json"
with zipfile.ZipFile(src) as a, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as b:
    assert name in a.namelist(), "this isn't the Aura Test app"
    for i in a.infolist():   # ZipInfo is reused so the executable keeps its permissions
        b.writestr(i, json.dumps(data, ensure_ascii=False).encode() if i.filename == name else a.read(i), zipfile.ZIP_DEFLATED)
print(f"{out}: {len(data)} songs")
