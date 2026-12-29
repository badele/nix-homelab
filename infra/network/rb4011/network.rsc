# network.rsc: container network of the RB4011 (router-ladbedroom), RouterOS 7.23
# Already applied (feasibility test); kept to rebuild the router after a reset.
# Tang is published on the infra VLAN (244): http://192.168.244.253:7654, and on the mgmt
# address 192.168.240.253:7654 for the Proxmox node pve-01 only (192.168.240.16).
# Import: /import file-name=network.rsc verbose=yes

# --- Network: a dedicated bridge, the router is 172.17.0.253, the container 172.17.0.2
/interface/bridge/add name=containers comment="containers (tang)"
/ip/address/add address=172.17.0.253/24 interface=containers comment="containers (tang)"
/interface/veth/add name=veth-tang address=172.17.0.2/24 gateway=172.17.0.253 comment="tang"
/interface/bridge/port/add bridge=containers interface=veth-tang

# --- Who may reach Tang: the servers of the infra VLAN
/ip/firewall/address-list/add list=tang-clients address=192.168.244.0/24 comment="infra servers"
/ip/firewall/address-list/add list=tang-clients address=192.168.240.16 comment="pve-01 (encrypted ZFS dataset)"

# --- Publish Tang only on the infra address of the router (192.168.244.253:7654 -> 172.17.0.2:7654)
# dst-nat happens before the filter: the forward rules below see dst-address=172.17.0.2.
/ip/firewall/nat/add chain=dstnat action=dst-nat protocol=tcp dst-address=192.168.244.253 dst-port=7654 \
    to-addresses=172.17.0.2 to-ports=7654 comment="tang: publish on the infra VLAN (192.168.244.253)"
# pve-01 only has a mgmt address: same L2 as 192.168.240.253, no detour through the .254 router
/ip/firewall/nat/add chain=dstnat action=dst-nat protocol=tcp src-address=192.168.240.16 dst-address=192.168.240.253 \
    dst-port=7654 to-addresses=172.17.0.2 to-ports=7654 comment="tang: publish for pve-01 (192.168.240.253)"

# --- Firewall: only tang-clients -> 172.17.0.2:7654; the container opens nothing itself
# (connection-state=new so that replies keep flowing through established/related)
/ip/firewall/filter/add chain=forward action=accept protocol=tcp dst-address=172.17.0.2 dst-port=7654 \
    src-address-list=tang-clients connection-state=new comment="tang: allow servers" place-before=0
/ip/firewall/filter/add chain=forward action=drop dst-address=172.17.0.2 connection-state=new \
    comment="tang: drop other clients" place-before=1
/ip/firewall/filter/add chain=forward action=drop src-address=172.17.0.0/24 connection-state=new \
    comment="tang: container has no outbound access" place-before=2
/ip/firewall/filter/add chain=input action=drop src-address=172.17.0.0/24 \
    comment="tang: container cannot reach the router" place-before=3

# --- Containers: temporary extraction directory on the internal flash
/container/config/set tmpdir=containers/tmp
