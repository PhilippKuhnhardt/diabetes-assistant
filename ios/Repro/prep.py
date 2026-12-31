"""Temporary: leave only yesterday and one earlier day to check on the test server."""
import json, urllib.request
B = "http://127.0.0.1:8765"
def get(p): return json.load(urllib.request.urlopen(B + p))
def post(p, b):
    r = urllib.request.Request(B + p, json.dumps(b).encode(), {"Content-Type": "application/json", "Origin": B})
    return json.load(urllib.request.urlopen(r))
rows = get("/api/review/pending")["open"]
print(rows)
for row in rows[:-1]:
    d = get("/api/day?date=" + row["day"])
    if row is rows[0]:
        continue
    for m in d["meals"]:
        post("/api/analysis/exclusion", {"meal_id": m["id"], "day": row["day"], "excluded": True})
rows = get("/api/review/pending")["open"]
print(rows)
for row in rows: print(row["day"], get("/api/day?date=" + row["day"])["review"])
