# merged-root-consumer — GIS-346 demo

Demonstrates the **materialized merged FGLLDPATH root**
([GIS-346](https://4js.atlassian.net/browse/GIS-346), spec:
[`specs/package-layout-materialized-root.md`](../../../specs/package-layout-materialized-root.md)),
end to end and fully offline: the dependency packages are packed from
[`providers/`](providers/) and served by the functional suite's mock registry
on `127.0.0.1` — no live registry, no auth.

## What GIS-346 changed

Before, `fglpkg env` emitted **one FGLLDPATH entry per installed package**
(the raw store dir `.fglpkg/packages/<name>/`). For `PACKAGE`-based packages
that defeats the point of `PACKAGE` ("one topdir serves all"), is slow to
resolve at scale, mis-resolves when the package name differs from its
namespace (GIS-358), and turns a shared-namespace mistake into a silent,
order-dependent wrong-module load (GIS-346 §3 / GIS-359 — see the
[`shadow-v5-consumer`](../shadow-v5-consumer/) sample for that gap
demonstrated on flat modules, where it still exists by design).

Now, install materializes every namespaced `.42m` into one derived,
rebuildable cache — `.fglpkg/merged/<namespace-path>/<Module>.42m`,
hard-linked (copy fallback) — and `fglpkg env` emits **that single entry**,
dropping each fully-covered store dir from FGLLDPATH.

## The cast

| Package | Declares | Demonstrates |
|---|---|---|
| `acme-dblib` | `PACKAGE com.acme.db` | name ≠ namespace, still resolves (GIS-358) |
| `acme-strutils` | `PACKAGE com.acme.util` | second namespace, same single merged entry |
| `legacy-report` | no `PACKAGE` (flat root module) | legacy passthrough: store dir stays on FGLLDPATH |
| `clash-dblib` | `PACKAGE com.acme.db` **too** | install hard-fails naming both packages (GIS-359) |

`consumer.4gl` imports all three installable packages:

```4gl
IMPORT FGL com.acme.db.Connection   -- via .fglpkg/merged/com/acme/db/
IMPORT FGL com.acme.util.Strings    -- via .fglpkg/merged/com/acme/util/
IMPORT FGL Report                   -- via .fglpkg/packages/legacy-report/
```

## Targets

```
make run       pack providers → mock-registry install → show merged root,
               lock ownership, FGLLDPATH → compile + run consumer.4gl
make where     fglcomp --verbose: watch each IMPORT FGL resolve out of the
               merged root vs the retained legacy store dir
make relink    rm -rf .fglpkg/merged, then rebuild it offline with
               `fglpkg relink --local` (the merged root is a derived cache)
make clash     install clash-dblib on top → hard error, merged root intact
make clean
```

Requires a Genero SDK (`fglcomp`/`fglrun` on PATH) and `python3`. The
repo-built `bin/fglpkg-go` is compiled on demand.

## What to look for in the output

- `install` prints the merged tree: `Connection.42m` and `Strings.42m`
  side by side under `.fglpkg/merged/com/acme/`, and `fglpkg.lock` records
  `generoPackages` + `materialized` per package (install/remove keep the
  root current; `relink` recovers it).
- `run` prints FGLLDPATH: exactly **one** `.fglpkg/merged` entry plus the
  `legacy-report` store dir — not one entry per package.
- `where` shows `fglcomp` parsing the namespaced modules from
  `.fglpkg/merged/...` and `Report` from `.fglpkg/packages/legacy-report/`.
- `clash` aborts with `... both declare the Genero PACKAGE namespace
  "com.acme.db" ... Refusing to merge: a namespace can be owned by only one
  package.` — the silent-shadowing failure mode, made loud.

## Hermetic-registry mechanics

`with-registry.sh` starts
[`tests/functional/mock/registry_server.py`](../../../tests/functional/mock/registry_server.py)
over the fixtures in `registry-fixtures/` (zips packed from `providers/` by
`make fixtures`, plus `packages.json` generated from `packages.json.in` with
the local Genero major as the artifact variant), points `FGLPKG_REGISTRY` at
it for one command, and shuts it down again.
