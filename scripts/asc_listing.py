#!/usr/bin/env python3
"""Fills in the App Store listing from AppStore/metadata.json through the App Store Connect API,
and optionally submits the version for review.

    asc_listing.py apply  [--metadata AppStore/metadata.json]
    asc_listing.py submit [--metadata AppStore/metadata.json]
    asc_listing.py promo  [--metadata AppStore/metadata.json]

"promo" changes only the promotional text, on every version that has the listing's locale. Apple
lets promotional text change at any time without a new version or review.

Sets: content rights, categories, subtitle, privacy policy URL, age rating answers, version number,
copyright, release type, description, keywords, promotional text, support/marketing URLs, App
Review contact and notes, screenshots, and the build. Apple's web interface is still needed for the
things the API doesn't cover: agreements, tax and banking, price, App Privacy answers, EU trader status.

Credentials: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (same as asc_signing.py).
"""
import argparse
import hashlib
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asc_signing import ASCError, Client  # noqa: E402

EDITABLE_VERSION_STATES = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED",
                           "INVALID_BINARY", "WAITING_FOR_REVIEW_CANCELLED"}

# Age rating: answer "none" to every content question and "no" to every capability question.
# Only attributes the API returns are sent, so new or retired questions don't break the run.
AGE_BOOL_FALSE = {"gambling", "unrestrictedWebAccess", "lootBox", "messagingAndChat", "parentalControls",
                  "ageAssurance", "userGeneratedContent", "advertising", "healthOrWellnessTopics",
                  "datingAndRelationships"}
AGE_SKIP = {"kidsAgeBand", "ageRatingOverride", "ageRatingOverrideV2", "koreaAgeRatingOverride",
            "developerAgeRatingInfoUrl", "seventeenPlus", "gracRatingClassificationNumber"}


def log(msg):
    print(msg, flush=True)


def warn(msg):
    print(f"::warning::{msg}", flush=True)


def q(params):
    return "?" + urllib.parse.urlencode(params)


class Listing:
    def __init__(self, meta):
        self.m = meta
        self.c = Client()
        apps = self.c.call("GET", "/apps" + q({"filter[bundleId]": meta["bundle_id"]}))["data"]
        app = next((a for a in apps if a["attributes"]["bundleId"] == meta["bundle_id"]), None)
        if not app:
            raise SystemExit(f"::error::No app with bundle ID {meta['bundle_id']} in App Store Connect")
        self.app_id = app["id"]
        log(f"App: {app['attributes']['name']} ({self.app_id})")

    # -- app level ---------------------------------------------------------------------------

    def content_rights(self):
        self.c.call("PATCH", f"/apps/{self.app_id}", {"data": {"type": "apps", "id": self.app_id,
                    "attributes": {"contentRightsDeclaration": self.m["content_rights"]}}})
        log("Content rights: does not use third-party content")

    def app_info(self):
        infos = self.c.call("GET", f"/apps/{self.app_id}/appInfos")["data"]
        def state(i):
            a = i["attributes"]
            return a.get("state") or a.get("appStoreState") or ""
        info = next((i for i in infos if state(i) not in ("READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "REPLACED_WITH_NEW_INFO")), infos[0])
        info_id = info["id"]
        self.c.call("PATCH", f"/appInfos/{info_id}", {"data": {"type": "appInfos", "id": info_id, "relationships": {
            "primaryCategory": {"data": {"type": "appCategories", "id": self.m["primary_category"]}},
            "secondaryCategory": {"data": {"type": "appCategories", "id": self.m["secondary_category"]}}}}})
        log(f"Categories: {self.m['primary_category']}, {self.m['secondary_category']}")

        locs = self.c.call("GET", f"/appInfos/{info_id}/appInfoLocalizations")["data"]
        loc = next((l for l in locs if l["attributes"]["locale"] == self.m["locale"]), None)
        attrs = {"subtitle": self.m["subtitle"], "privacyPolicyUrl": self.m["privacy_policy_url"]}
        if loc:
            self.c.call("PATCH", f"/appInfoLocalizations/{loc['id']}",
                        {"data": {"type": "appInfoLocalizations", "id": loc["id"], "attributes": attrs}})
        else:
            attrs.update(locale=self.m["locale"], name=self.m.get("name", "Glass HTML Studio"))
            self.c.call("POST", "/appInfoLocalizations", {"data": {"type": "appInfoLocalizations", "attributes": attrs,
                        "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info_id}}}}})
        log("Subtitle and privacy policy URL set")
        self.age_rating(info_id)

    def age_rating(self, info_id):
        decl = self.c.call("GET", f"/appInfos/{info_id}/ageRatingDeclaration")["data"]
        attrs = {}
        for key, value in decl["attributes"].items():
            if key in AGE_SKIP:
                continue
            if key in AGE_BOOL_FALSE or isinstance(value, bool):
                attrs[key] = False
            else:
                attrs[key] = "NONE"
        # Apple adds questions over time and an unanswered one carries no type. When Apple reports the
        # expected type of an answer, use it ("no" for yes/no questions, "none" for frequency ones).
        last = None
        for _ in range(8):
            try:
                self.c.call("PATCH", f"/ageRatingDeclarations/{decl['id']}",
                            {"data": {"type": "ageRatingDeclarations", "id": decl["id"], "attributes": attrs}})
                log(f"Age rating: {len(attrs)} answers set (no restricted content, no unrestricted web access)")
                return
            except ASCError as e:
                last = e
                fixes = re.findall(r"attribute '(\w+)'\.? Expected an? (\w+)", str(e))
                if not fixes:
                    break
                for name, expected in fixes:
                    attrs[name] = False if expected.upper() == "BOOLEAN" else "NONE"
                log(f"Age rating: corrected answer types for {', '.join(n for n, _ in fixes)}")
        log(f"Age rating answers sent: {json.dumps(attrs, sort_keys=True)}")
        warn(f"Age rating not set automatically; answer it in App Information > Age Rating. {last}")

    # -- version -----------------------------------------------------------------------------

    def version(self):
        versions = self.c.call("GET", f"/apps/{self.app_id}/appStoreVersions" + q({"filter[platform]": "IOS", "limit": 20}))["data"]
        def state(v):
            a = v["attributes"]
            return a.get("appVersionState") or a.get("appStoreState") or ""
        editable = [v for v in versions if state(v) in EDITABLE_VERSION_STATES]
        attrs = {"versionString": self.m["version"], "copyright": self.m["copyright"], "releaseType": self.m["release_type"]}
        if editable:
            v = editable[0]
            self.c.call("PATCH", f"/appStoreVersions/{v['id']}", {"data": {"type": "appStoreVersions", "id": v["id"], "attributes": attrs}})
        else:
            v = self.c.call("POST", "/appStoreVersions", {"data": {"type": "appStoreVersions",
                "attributes": dict(attrs, platform="IOS"),
                "relationships": {"app": {"data": {"type": "apps", "id": self.app_id}}}}})["data"]
        self.version_id = v["id"]
        log(f"Version {self.m['version']}: copyright set, release {self.m['release_type']}")

        locs = self.c.call("GET", f"/appStoreVersions/{self.version_id}/appStoreVersionLocalizations")["data"]
        loc = next((l for l in locs if l["attributes"]["locale"] == self.m["locale"]), None)
        attrs = {"description": self.m["description"], "keywords": self.m["keywords"],
                 "promotionalText": self.m["promotional_text"], "supportUrl": self.m["support_url"],
                 "marketingUrl": self.m["marketing_url"]}
        if loc:
            self.c.call("PATCH", f"/appStoreVersionLocalizations/{loc['id']}",
                        {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": attrs}})
            self.loc_id = loc["id"]
        else:
            self.loc_id = self.c.call("POST", "/appStoreVersionLocalizations", {"data": {"type": "appStoreVersionLocalizations",
                "attributes": dict(attrs, locale=self.m["locale"]),
                "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": self.version_id}}}}})["data"]["id"]
        log("Description, keywords, promotional text and URLs set")

    def promo(self):
        versions = self.c.call("GET", f"/apps/{self.app_id}/appStoreVersions" + q({"filter[platform]": "IOS", "limit": 20}))["data"]
        changed = 0
        for v in versions:
            a = v["attributes"]
            state = a.get("appVersionState") or a.get("appStoreState") or ""
            locs = self.c.call("GET", f"/appStoreVersions/{v['id']}/appStoreVersionLocalizations")["data"]
            for loc in locs:
                if loc["attributes"]["locale"] != self.m["locale"]:
                    continue
                try:
                    self.c.call("PATCH", f"/appStoreVersionLocalizations/{loc['id']}", {"data": {
                        "type": "appStoreVersionLocalizations", "id": loc["id"],
                        "attributes": {"promotionalText": self.m["promotional_text"]}}})
                    changed += 1
                    log(f"Promotional text set on version {a.get('versionString')} ({state})")
                except ASCError as e:
                    warn(f"Version {a.get('versionString')} ({state}): {e}")
        if not changed:
            raise SystemExit("::error::Promotional text wasn't changed on any version")

    def review_details(self):
        r = self.m["review"]
        attrs = {"contactFirstName": r["first_name"], "contactLastName": r["last_name"], "contactEmail": r["email"],
                 "contactPhone": r["phone"], "demoAccountRequired": False, "notes": r["notes"]}
        existing = self.c.call("GET", f"/appStoreVersions/{self.version_id}/appStoreReviewDetail").get("data")
        if existing:
            self.c.call("PATCH", f"/appStoreReviewDetails/{existing['id']}",
                        {"data": {"type": "appStoreReviewDetails", "id": existing["id"], "attributes": attrs}})
        else:
            self.c.call("POST", "/appStoreReviewDetails", {"data": {"type": "appStoreReviewDetails", "attributes": attrs,
                        "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": self.version_id}}}}})
        log("App Review contact and notes set")

    def build(self, wait_minutes=40):
        wanted = self.m["build"]
        deadline = time.time() + wait_minutes * 60
        while True:
            builds = self.c.call("GET", "/builds" + q({"filter[app]": self.app_id, "filter[version]": wanted,
                                                       "filter[preReleaseVersion.version]": self.m["version"]}))["data"]
            b = builds[0] if builds else None
            state = b["attributes"].get("processingState") if b else "NOT_FOUND"
            if state == "VALID":
                break
            if state in ("FAILED", "INVALID"):
                raise SystemExit(f"::error::Build {wanted} processing state is {state}")
            if time.time() > deadline:
                raise SystemExit(f"::error::Build {wanted} not ready after {wait_minutes} minutes (state {state})")
            log(f"Build {wanted}: {state}, waiting…")
            time.sleep(60)
        self.c.call("PATCH", f"/appStoreVersions/{self.version_id}/relationships/build",
                    {"data": {"type": "builds", "id": b["id"]}})
        log(f"Build {wanted} attached to version {self.m['version']}")

    # -- screenshots -------------------------------------------------------------------------

    def screenshots(self, repo_root):
        sets = self.c.call("GET", f"/appStoreVersionLocalizations/{self.loc_id}/appScreenshotSets")["data"]
        by_type = {s["attributes"]["screenshotDisplayType"]: s["id"] for s in sets}
        for display_type, folder in self.m["screenshots"].items():
            path = os.path.join(repo_root, folder)
            files = sorted(f for f in os.listdir(path) if f.lower().endswith(".png")) if os.path.isdir(path) else []
            if not files:
                warn(f"No screenshots in {folder}; skipping {display_type}")
                continue
            set_id = by_type.get(display_type)
            if set_id:
                for old in self.c.call("GET", f"/appScreenshotSets/{set_id}/appScreenshots")["data"]:
                    self.c.call("DELETE", f"/appScreenshots/{old['id']}")
            else:
                set_id = self.c.call("POST", "/appScreenshotSets", {"data": {"type": "appScreenshotSets",
                    "attributes": {"screenshotDisplayType": display_type},
                    "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": self.loc_id}}}}})["data"]["id"]
            for name in files[:10]:
                self.upload_screenshot(set_id, os.path.join(path, name))
            log(f"{display_type}: {min(len(files), 10)} screenshots uploaded")

    def upload_screenshot(self, set_id, file_path):
        with open(file_path, "rb") as f:
            data = f.read()
        shot = self.c.call("POST", "/appScreenshots", {"data": {"type": "appScreenshots",
            "attributes": {"fileName": os.path.basename(file_path), "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": set_id}}}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            chunk = data[op["offset"]:op["offset"] + op["length"]]
            req = urllib.request.Request(op["url"], data=chunk, method=op["method"],
                                         headers={h["name"]: h["value"] for h in op.get("requestHeaders", [])})
            with urllib.request.urlopen(req, timeout=120):
                pass
        self.c.call("PATCH", f"/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"],
                    "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        for _ in range(30):
            state = self.c.call("GET", f"/appScreenshots/{shot['id']}")["data"]["attributes"].get("assetDeliveryState") or {}
            if state.get("state") == "COMPLETE":
                return
            if state.get("state") == "FAILED":
                raise SystemExit(f"::error::{os.path.basename(file_path)} rejected: {state.get('errors')}")
            time.sleep(4)
        warn(f"{os.path.basename(file_path)} still processing")

    # -- submission --------------------------------------------------------------------------

    def submit(self):
        existing = self.c.call("GET", "/reviewSubmissions" + q({"filter[app]": self.app_id, "filter[platform]": "IOS",
                                                                "filter[state]": "READY_FOR_REVIEW"}))["data"]
        if existing:
            sub_id = existing[0]["id"]
        else:
            sub_id = self.c.call("POST", "/reviewSubmissions", {"data": {"type": "reviewSubmissions",
                "attributes": {"platform": "IOS"},
                "relationships": {"app": {"data": {"type": "apps", "id": self.app_id}}}}})["data"]["id"]
        items = self.c.call("GET", f"/reviewSubmissions/{sub_id}/items")["data"]
        if not items:
            self.c.call("POST", "/reviewSubmissionItems", {"data": {"type": "reviewSubmissionItems",
                "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": sub_id}},
                                  "appStoreVersion": {"data": {"type": "appStoreVersions", "id": self.version_id}}}}})
        self.c.call("PATCH", f"/reviewSubmissions/{sub_id}", {"data": {"type": "reviewSubmissions", "id": sub_id,
                    "attributes": {"submitted": True}}})
        log(f"Submitted version {self.m['version']} for App Review")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("command", choices=["apply", "submit", "age-rating", "promo"])
    p.add_argument("--metadata", default="AppStore/metadata.json")
    args = p.parse_args()
    with open(args.metadata) as f:
        meta = json.load(f)
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    try:
        listing = Listing(meta)
        if args.command == "promo":
            listing.promo()
            return
        if args.command == "age-rating":
            infos = listing.c.call("GET", f"/apps/{listing.app_id}/appInfos")["data"]
            for info in infos:
                listing.age_rating(info["id"])
            return
        listing.content_rights()
        listing.app_info()
        listing.version()
        listing.review_details()
        listing.screenshots(repo_root)
        listing.build()
        if args.command == "submit":
            listing.submit()
    except ASCError as e:
        sys.exit(f"::error::{e}")


if __name__ == "__main__":
    main()
