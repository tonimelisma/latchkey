#!/usr/bin/env python3
"""Prints the commit the newest published image was built from (its label
org.opencontainers.image.revision), or nothing when there is no such image yet.

    scripts/image-commit.py latchkey-relay

Reads ghcr.io as anyone may, without signing in and without Docker. Python 3 standard library.
"""
import json
import sys
import urllib.error
import urllib.request

INDEX = "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json"
MANIFEST = "application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"


def main(name):
    repo = "tonimelisma/" + name

    def get(path, accept=None, token=None):
        head = {k: v for k, v in {"Accept": accept, "Authorization": token and f"Bearer {token}"}.items() if v}
        with urllib.request.urlopen(urllib.request.Request("https://ghcr.io" + path, headers=head), timeout=30) as r:
            return json.load(r)

    token = get(f"/token?service=ghcr.io&scope=repository:{repo}:pull")["token"]
    try:
        index = get(f"/v2/{repo}/manifests/latest", INDEX, token)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return
        raise
    first = next(m for m in index["manifests"] if m["platform"]["os"] == "linux")
    manifest = get(f"/v2/{repo}/manifests/{first['digest']}", MANIFEST, token)
    config = get(f"/v2/{repo}/blobs/{manifest['config']['digest']}", None, token)
    print(config["config"]["Labels"]["org.opencontainers.image.revision"])


if __name__ == "__main__":
    main(*sys.argv[1:])
