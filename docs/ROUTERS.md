# Tested routers

Routers Doorman has been run on. To add yours, run this on the router and
post the line it prints (in the tester group, or as a GitHub issue):

```sh
doorman doctor --report
```

"small mode" means the router runs in small-router mode (64–128 MB RAM or
little free flash); see the README.

| Router | Target | OpenWrt | RAM | Result | Notes |
|---|---|---|---|---|---|
| JioRouter AX6000 JIDU6101 | mediatek/filogic | 25.12.6 aarch64_cortex-a53 | 484 MB | works | Main development router. PPPoE, SQM cake. |
