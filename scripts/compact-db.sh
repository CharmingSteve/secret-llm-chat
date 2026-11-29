#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

docker compose exec -T mongodb mongosh --quiet LibreChat --eval '
  for (const collection of ["messages", "conversations"]) {
    const result = db.runCommand({ compact: collection, force: true });
    if (!result.ok) {
      print(EJSON.stringify({ collection, error: result.errmsg, ok: 0 }));
      quit(1);
    }
    print(EJSON.stringify({
      collection,
      ok: 1,
      bytesFreed: result.bytesFreed === undefined ? null : result.bytesFreed
    }));
  }
'
