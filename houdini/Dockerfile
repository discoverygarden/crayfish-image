# SEC-3109 POC: Houdini on scyllaridae (isle-buildkit) with DGI additions.
# Tag is the isle-buildkit release; Renovate bumps it.
FROM islandora/houdini:7.1.5

# Adds HOUDINI_DENSITY (pre-read -density) on top of upstream cmd.sh.
COPY --chmod=0755 cmd.sh /app/cmd.sh
