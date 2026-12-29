# tang.rsc: Tang container of the RB4011 (router-ladbedroom), RouterOS 7.23
# Prerequisites: network.rsc applied, then `just mikrotik-tang-upload` (uploads tang.tar,
# tang.rsc and the keys into tang-db/). Import once: /import file-name=tang.rsc verbose=yes
# Image update: see README.md (stop, remove, add again; the keys stay in tang-db/).

# --- Keys: tang-db/ (flash) mounted on /var/db/tang
# RouterOS 7.21+: mounts are grouped in lists (list=, then mountlists= on the container).
# Older syntax, if Tab does not offer list=: name=tang-db ... and mounts=tang-db below.
/container/mounts/add list=tang src=/tang-db dst=/var/db/tang comment="tang keys"

# --- Container from the Nix image (entrypoint: tangd --listen --port=7654 /var/db/tang)
/container/add file=tang.tar interface=veth-tang root-dir=containers/tang mountlists=tang \
    logging=yes start-on-boot=yes comment="tang"

# Wait for status=stopped (image extracted), then start it:
#   /container/print
#   /container/start [find comment="tang"]
