#!/usr/bin/env python3
"""Minimal App Store Connect API client, authenticated with the ES256 API key.

Usage: python3 Scripts/asc_api.py <command> [args...]

Commands:
  get-version <platform> <version>   Show the appStoreVersion resource (IOS|MAC_OS, e.g. "1.0.1")
  set-notes <platform> <version> <locale> <text>   Set "What's New" for a version localization
  set-description <platform> <version> <locale> <text>   Set the app description
  upload-screenshots <platform> <version> <locale> <displayType> <file>...
      Upload one or more screenshots, appended to the set for displayType
      (e.g. APP_IPHONE_67, APP_IPAD_PRO_3GEN_129, APP_DESKTOP). Creates the
      set if it doesn't exist yet.
  create-version <platform> <version>   Create a new appStoreVersion (IOS|MAC_OS|TV_OS); Apple
      copies the previous version's metadata, "What's New" starts empty
  attach-build <platform> <version> <buildNumber>   Select the uploaded build for a version
  submit-review <platform> <version>   Send a version (with its build) to App Review
  sales [from] [to]                  Downloads from the daily sales reports, per app and per month
      (first downloads, redownloads, updates, in-app purchases). Dates are YYYY-MM-DD,
      Pacific time like the reports; defaults to the last 30 available days.
      Needs ASC_VENDOR_NUMBER and a key with the Sales role. Reports are cached in
      build/sales-reports/, one file per day.

Credentials come from Config/appstoreconnect.env (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH).
"""
import base64
import collections
import csv
import datetime
import gzip
import io
import hashlib
import json
import os
import sys
import time
import urllib.request
import urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENV_FILE = os.path.join(ROOT, "Config", "appstoreconnect.env")
BUNDLE_ID = "com.scunio.Chunky"
API_BASE = "https://api.appstoreconnect.apple.com/v1"


def load_env():
    if os.path.exists(ENV_FILE):
        with open(ENV_FILE) as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                os.environ.setdefault(k, os.path.expandvars(v.strip('"')))
    for key in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"):
        if key not in os.environ:
            sys.exit(f"error: manca {key} (vedi {ENV_FILE})")


def make_jwt():
    # Deferred import: cryptography is not a stdlib dependency, only needed here.
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, utils

    key_id = os.environ["ASC_KEY_ID"]
    issuer_id = os.environ["ASC_ISSUER_ID"]
    key_path = os.environ["ASC_KEY_PATH"]

    with open(key_path, "rb") as f:
        private_key = serialization.load_pem_private_key(f.read(), password=None)

    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    now = int(time.time())
    payload = {
        "iss": issuer_id,
        "iat": now,
        "exp": now + 19 * 60,
        "aud": "appstoreconnect-v1",
    }

    def b64url(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

    signing_input = f"{b64url(json.dumps(header, separators=(',', ':')).encode())}.{b64url(json.dumps(payload, separators=(',', ':')).encode())}"
    der_sig = private_key.sign(signing_input.encode(), ec.ECDSA(hashes.SHA256()))
    r, s = utils.decode_dss_signature(der_sig)
    raw_sig = r.to_bytes(32, "big") + s.to_bytes(32, "big")
    return f"{signing_input}.{b64url(raw_sig)}"


def call(method, path, body=None):
    token = make_jwt()
    url = path if path.startswith("http") else f"{API_BASE}{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        print(e.read().decode(), file=sys.stderr)
        raise


def get_app_id():
    res = call("GET", f"/apps?filter[bundleId]={BUNDLE_ID}")
    items = res.get("data", [])
    if not items:
        sys.exit(f"error: nessuna app trovata con bundle ID {BUNDLE_ID}")
    return items[0]["id"]


def get_version(app_id, platform, version_string):
    res = call(
        "GET",
        f"/apps/{app_id}/appStoreVersions"
        f"?filter[platform]={platform}&filter[versionString]={version_string}"
        f"&include=appStoreVersionLocalizations",
    )
    items = res.get("data", [])
    if not items:
        return None, res
    return items[0], res


def cmd_get_version(platform, version_string):
    app_id = get_app_id()
    version, res = get_version(app_id, platform, version_string)
    print(json.dumps(res, indent=2))


def cmd_set_notes(platform, version_string, locale, text):
    app_id = get_app_id()
    version, res = get_version(app_id, platform, version_string)
    if version is None:
        sys.exit(f"error: versione {version_string} ({platform}) non trovata su App Store Connect")
    loc = next(
        (l for l in res.get("included", []) if l["attributes"]["locale"] == locale),
        None,
    )
    if loc is None:
        sys.exit(f"error: nessuna localizzazione '{locale}' per la versione {version_string}")
    call(
        "PATCH",
        f"/appStoreVersionLocalizations/{loc['id']}",
        {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": {"whatsNew": text}}},
    )
    print(f"ok: whatsNew aggiornato per {locale} su {version_string} ({platform})")


def cmd_set_description(platform, version_string, locale, text):
    app_id = get_app_id()
    version, res = get_version(app_id, platform, version_string)
    if version is None:
        sys.exit(f"error: versione {version_string} ({platform}) non trovata su App Store Connect")
    loc = next(
        (l for l in res.get("included", []) if l["attributes"]["locale"] == locale),
        None,
    )
    if loc is None:
        sys.exit(f"error: nessuna localizzazione '{locale}' per la versione {version_string}")
    call(
        "PATCH",
        f"/appStoreVersionLocalizations/{loc['id']}",
        {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": {"description": text}}},
    )
    print(f"ok: description aggiornata per {locale} su {version_string} ({platform})")


def cmd_upload_screenshots(platform, version_string, locale, display_type, *file_paths):
    if not file_paths:
        sys.exit("error: nessun file specificato")
    app_id = get_app_id()
    version, res = get_version(app_id, platform, version_string)
    if version is None:
        sys.exit(f"error: versione {version_string} ({platform}) non trovata su App Store Connect")
    loc = next(
        (l for l in res.get("included", []) if l["attributes"]["locale"] == locale),
        None,
    )
    if loc is None:
        sys.exit(f"error: nessuna localizzazione '{locale}' per la versione {version_string}")

    sets_res = call("GET", f"/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")
    set_id = next(
        (s["id"] for s in sets_res.get("data", []) if s["attributes"]["screenshotDisplayType"] == display_type),
        None,
    )
    if set_id is None:
        created = call(
            "POST",
            "/appScreenshotSets",
            {
                "data": {
                    "type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": display_type},
                    "relationships": {
                        "appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}
                    },
                }
            },
        )
        set_id = created["data"]["id"]
        print(f"creato set {display_type} ({set_id})")

    for path in file_paths:
        with open(path, "rb") as f:
            content = f.read()
        file_name = os.path.basename(path)
        reserved = call(
            "POST",
            "/appScreenshots",
            {
                "data": {
                    "type": "appScreenshots",
                    "attributes": {"fileName": file_name, "fileSize": len(content)},
                    "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": set_id}}},
                }
            },
        )
        shot_id = reserved["data"]["id"]
        for op in reserved["data"]["attributes"]["uploadOperations"]:
            chunk = content[op["offset"]: op["offset"] + op["length"]]
            req = urllib.request.Request(op["url"], data=chunk, method=op["method"])
            for h in op["requestHeaders"]:
                req.add_header(h["name"], h["value"])
            with urllib.request.urlopen(req):
                pass
        checksum = hashlib.md5(content).hexdigest()
        call(
            "PATCH",
            f"/appScreenshots/{shot_id}",
            {"data": {"type": "appScreenshots", "id": shot_id, "attributes": {"uploaded": True, "sourceFileChecksum": checksum}}},
        )
        print(f"caricato: {file_name} -> {display_type}")


# Product Type Identifiers of the sales reports, grouped the way App Store Connect shows them.
# https://developer.apple.com/help/app-store-connect/reference/product-type-identifiers
SALES_KINDS = {
    "primi download": {"1", "1F", "1T", "F1"},
    "ripetuti": {"3", "3F", "3T", "F3"},
    "aggiornamenti": {"7", "7F", "7T", "F7"},
    "in-app": {"IA1", "IA9", "IAY", "IAC", "FI1", "IA1-M", "IA9-M", "IAY-M", "IAC-M"},
}
SALES_CACHE = os.path.join(ROOT, "build", "sales-reports")


def fetch_sales_day(day):
    """Rows of the daily SALES SUMMARY report for one day, cached on disk. [] when Apple has none."""
    os.makedirs(SALES_CACHE, exist_ok=True)
    path = os.path.join(SALES_CACHE, f"{day}.tsv")
    if not os.path.exists(path):
        vendor = os.environ.get("ASC_VENDOR_NUMBER") or sys.exit(
            f"error: manca ASC_VENDOR_NUMBER (vedi {ENV_FILE})"
        )
        url = (
            f"{API_BASE}/salesReports?filter[frequency]=DAILY&filter[reportType]=SALES"
            f"&filter[reportSubType]=SUMMARY&filter[version]=1_1"
            f"&filter[vendorNumber]={vendor}&filter[reportDate]={day}"
        )
        req = urllib.request.Request(url)
        req.add_header("Authorization", f"Bearer {make_jwt()}")
        req.add_header("Accept", "application/a-gzip")
        try:
            with urllib.request.urlopen(req) as resp:
                text = gzip.decompress(resp.read()).decode()
        except urllib.error.HTTPError as e:
            body = e.read().decode()
            if e.code != 404:
                print(body, file=sys.stderr)
                raise
            # 404 means no sales that day. Don't cache days Apple may not have published yet.
            if day >= datetime.date.today() - datetime.timedelta(days=3):
                return []
            text = ""
        with open(path, "w") as f:
            f.write(text)
    with open(path) as f:
        text = f.read()
    return list(csv.DictReader(io.StringIO(text), delimiter="\t")) if text else []


def cmd_sales(start=None, end=None):
    # Daily reports for day D are published the morning after (Pacific), so yesterday may be missing.
    end_day = datetime.date.fromisoformat(end) if end else datetime.date.today() - datetime.timedelta(days=2)
    start_day = datetime.date.fromisoformat(start) if start else end_day - datetime.timedelta(days=29)
    if start_day > end_day:
        sys.exit("error: la data iniziale viene dopo quella finale")

    totals = collections.defaultdict(collections.Counter)    # app -> kind -> units
    monthly = collections.defaultdict(collections.Counter)   # (app, month) -> kind -> units
    devices = collections.defaultdict(collections.Counter)   # app -> device -> first downloads
    other = collections.Counter()                             # unknown product types
    day = start_day
    while day <= end_day:
        for row in fetch_sales_day(day):
            app, ptype, units = row["Title"], row["Product Type Identifier"], int(row["Units"])
            kind = next((k for k, ids in SALES_KINDS.items() if ptype in ids), None)
            if kind is None:
                other[ptype] += units
                continue
            totals[app][kind] += units
            monthly[(app, day.strftime("%Y-%m"))][kind] += units
            if kind == "primi download":
                devices[app][row["Device"]] += units
        day += datetime.timedelta(days=1)

    print(f"Report vendite dal {start_day} al {end_day} (ora del Pacifico)\n")
    kinds = list(SALES_KINDS)
    header = f"{'':<12}" + "".join(f"{k:>16}" for k in kinds)
    for app in sorted(totals, key=lambda a: -totals[a]["primi download"]):
        print(app)
        print(header)
        for (a, month), counts in sorted(monthly.items()):
            if a == app:
                print(f"{month:<12}" + "".join(f"{counts[k]:>16}" for k in kinds))
        print(f"{'totale':<12}" + "".join(f"{totals[app][k]:>16}" for k in kinds))
        print("  primi download per dispositivo: "
              + ", ".join(f"{d} {n}" for d, n in devices[app].most_common()))
        print()
    if not totals:
        print("nessun download nel periodo")
    if other:
        print("tipi non classificati: " + ", ".join(f"{t} {n}" for t, n in other.most_common()))


def cmd_create_version(platform, version_string):
    app_id = get_app_id()
    existing, _ = get_version(app_id, platform, version_string)
    if existing is not None:
        print(f"ok: {version_string} ({platform}) esiste già, stato {existing['attributes']['appStoreState']}")
        return
    res = call("POST", "/appStoreVersions", {
        "data": {
            "type": "appStoreVersions",
            "attributes": {"platform": platform, "versionString": version_string},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
        }
    })
    print(f"ok: creata {version_string} ({platform}), id {res['data']['id']}")


def find_build(app_id, platform, build_number):
    res = call(
        "GET",
        f"/builds?filter[app]={app_id}&filter[version]={build_number}"
        f"&filter[preReleaseVersion.platform]={platform}",
    )
    items = res.get("data", [])
    if not items:
        sys.exit(f"error: build {build_number} ({platform}) non trovata")
    build = items[0]
    state = build["attributes"]["processingState"]
    if state != "VALID":
        sys.exit(f"error: build {build_number} non ancora utilizzabile (stato {state})")
    return build


def cmd_attach_build(platform, version_string, build_number):
    app_id = get_app_id()
    version, _ = get_version(app_id, platform, version_string)
    if version is None:
        sys.exit(f"error: versione {version_string} ({platform}) non trovata")
    build = find_build(app_id, platform, build_number)
    call(
        "PATCH",
        f"/appStoreVersions/{version['id']}/relationships/build",
        {"data": {"type": "builds", "id": build["id"]}},
    )
    print(f"ok: build {build_number} collegata a {version_string} ({platform})")


def cmd_submit_review(platform, version_string):
    app_id = get_app_id()
    version, _ = get_version(app_id, platform, version_string)
    if version is None:
        sys.exit(f"error: versione {version_string} ({platform}) non trovata")
    submission = call("POST", "/reviewSubmissions", {
        "data": {
            "type": "reviewSubmissions",
            "attributes": {"platform": platform},
            "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
        }
    })["data"]
    call("POST", "/reviewSubmissionItems", {
        "data": {
            "type": "reviewSubmissionItems",
            "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": submission["id"]}},
                "appStoreVersion": {"data": {"type": "appStoreVersions", "id": version["id"]}},
            },
        }
    })
    call("PATCH", f"/reviewSubmissions/{submission['id']}", {
        "data": {"type": "reviewSubmissions", "id": submission["id"], "attributes": {"submitted": True}}
    })
    print(f"ok: {version_string} ({platform}) inviata in revisione")


COMMANDS = {
    "sales": cmd_sales,
    "get-version": cmd_get_version,
    "set-notes": cmd_set_notes,
    "set-description": cmd_set_description,
    "upload-screenshots": cmd_upload_screenshots,
    "create-version": cmd_create_version,
    "attach-build": cmd_attach_build,
    "submit-review": cmd_submit_review,
}


def main():
    load_env()
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        sys.exit(__doc__)
    COMMANDS[sys.argv[1]](*sys.argv[2:])


if __name__ == "__main__":
    main()
