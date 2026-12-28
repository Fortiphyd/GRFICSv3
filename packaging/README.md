# Installing GRFICSv3 without Docker

These Debian packages run each GRFICS machine on its own VM, physical machine or incus container. They are built from the same sources as the Docker images and behave the same way. All of them are amd64 only.

How to use this guide:

- **VirtualBox:** read steps 1 to 4 for the overview, and use the [VirtualBox](#virtualbox) section for the exact settings.
- **Other hypervisors or physical machines:** follow steps 1 to 4, then check [Other hypervisors](#other-hypervisors).
- **incus containers:** get the packages (step 1), then go to [incus](#incus).

## The machines

| Machine | Package | System | Lab address | Open in a browser | Login |
| --- | --- | --- | --- | --- | --- |
| Router | `grfics-router` | Ubuntu 22.04 | `192.168.95.200` and `192.168.90.200` | port 5000 | `admin : password` |
| Simulation | `grfics-simulation` | Ubuntu 22.04 | `192.168.95.45` | port 80 | none |
| PLC | `grfics-plc` | Ubuntu 22.04 | `192.168.95.2` | port 8080 | `openplc : openplc` |
| Engineering workstation | `grfics-ews` | Ubuntu 22.04 | `192.168.95.5` | port 6080 | none |
| HMI | `grfics-hmi` | Ubuntu 22.04 | `192.168.90.107` | port 8080 | `admin : admin` |
| Kali | `grfics-kali` | Kali rolling | `192.168.90.6` | port 6080 | `kali : kali` |
| Caldera | `grfics-caldera` | Ubuntu 22.04 | `192.168.90.250` | port 8888 | `red : fortiphyd-red` |
| Wazuh (optional) | `grfics-wazuh` | Ubuntu 22.04 | `192.168.90.20` | port 5601 | `admin : admin` |
| Zeek (optional) | `grfics-zeek` | Ubuntu 22.04 | `192.168.90.30` | none | none |

Use a separate, fresh machine for each one. The packages change system services, and `grfics-ews` replaces any installed Firefox and Python 3.9.

These machines are vulnerable on purpose. Keep the lab networks isolated from anything you care about.

## Networks

Create three networks:

- **ICS**, `192.168.95.0/24`: simulation, PLC, engineering workstation and router.
- **DMZ**, `192.168.90.0/24`: HMI, Kali, Caldera, Wazuh, Zeek and router.
- **Admin**, any subnet with DHCP and internet access: every machine. It is used to install packages, and for the dashboard's background noise and Kali controls, so that this traffic stays out of what students monitor.

The ICS and DMZ networks must be isolated from each other and from your own network, with no DHCP server. Only the router connects them.

## 1. Get the packages

Releases after v1.3.4 have the packages attached: download the ones you need from the [Releases page](https://github.com/Fortiphyd/GRFICSv3/releases). For incus, put them in `packaging/dist/`.

To build them yourself instead:

On an Ubuntu 22.04 machine, install `git-lfs` and clone this repository with its tags. Each script lists what it needs at the top.

```bash
cd packaging
./build-router-deb.sh
./build-simulation-deb.sh
./build-plc-deb.sh
./build-hmi-deb.sh
./build-ews-deb.sh
./build-caldera-deb.sh
./build-kali-deb.sh
# Optional: Wazuh and Zeek
./build-wazuh-repo-deb.sh
./build-wazuh-deb.sh
./build-wazuh-agent-deb.sh
./build-zeek-deb.sh
```

The packages are written to `packaging/dist/`.

- The engineering workstation, Caldera and Zeek scripts need Docker on the build machine. The machines you install on don't.
- `build-plc-deb.sh` installs files outside this folder, so run it on a disposable machine.

## 2. Set the addresses

Set each machine's address before installing its package. On Ubuntu, save this as `/etc/netplan/60-grfics.yaml`, and change the interface name and the addresses:

```yaml
network:
  version: 2
  ethernets:
    eth1:                             # the lab interface, see "ip -br link"
      addresses: [192.168.90.107/24]  # this machine's address in the table
      link-local: []
      nameservers:
        addresses: [192.168.90.200]   # the router, on this machine's network
        search: ["~."]                # send every DNS lookup to the router
      routes:
        - to: 192.168.95.0/24         # the other lab network
          via: 192.168.90.200         # the router, on this machine's network
```

On ICS machines, swap `90` and `95` in the DNS, `to` and `via` lines. Then run `sudo netplan apply`.

**Router:** it has two lab interfaces. Give each one only its `addresses` and `link-local` lines, with no DNS or routes.

**Kali:** it uses NetworkManager instead of netplan. If the lab interface is `eth1`:

```bash
sudo nmcli connection add type ethernet con-name grfics-lab ifname eth1 autoconnect yes connection.autoconnect-priority 10 \
  ipv4.method manual ipv4.addresses 192.168.90.6/24 ipv4.never-default yes \
  ipv4.routes "192.168.95.0/24 192.168.90.200" \
  ipv4.dns 192.168.90.200 ipv4.dns-priority -1 ipv6.method disabled
sudo nmcli connection up grfics-lab
```

**DNS matters:** the router logs lookups, and Wazuh alerts on suspicious ones. A machine that uses another DNS server won't show up there.

**Machine names:** three machines find others by name. The names should lead to admin network addresses. In incus this works by itself if the containers are called `simulation` and `kali`. Elsewhere, add them to `/etc/hosts`:

| On this machine | Name to add |
| --- | --- |
| Simulation | `kali` |
| Engineering workstation, HMI | `simulation` |

## 3. Install

Install the router first, because the other machines use it for DNS. Copy each package to its machine, then:

```bash
sudo apt update
sudo apt install ./grfics-router_*.deb
```

Do the same for the simulation, PLC, engineering workstation, HMI, Kali and Caldera, in any order. Every machine needs internet access while installing.

The first HMI start takes a few minutes. Follow it with `journalctl -fu grfics-hmi-seed`.

### Wazuh

On the Wazuh machine (at least 4 GB of memory recommended):

```bash
sudo apt install ./grfics-wazuh-repo_*.deb
sudo apt update                               # needed: reads Wazuh's repository
sudo apt install ./grfics-wazuh_*.deb
```

Then add an agent to the router, HMI, engineering workstation and Zeek. Install it after the machine's own package, because it sets itself up according to what it finds:

```bash
sudo apt install ./grfics-wazuh-repo_*.deb
sudo apt update
sudo apt install ./grfics-wazuh-agent_*.deb
```

### Zeek

Zeek needs two more network interfaces, without addresses, that receive a copy of all ICS and DMZ traffic. How you do that depends on the hypervisor; look for "port mirroring", "SPAN" or "promiscuous mode". Zeek uses every Ethernet interface that has no IPv4 address; to choose them yourself, edit `/etc/default/grfics-zeek`.

If you add the interfaces after installing, run `sudo systemctl restart grfics-zeek-mirror`.

## 4. Check that it works

1. Open the dashboard at `http://192.168.95.45/`. The plant should be running, with the pressure near 2700 kPa.
2. Open the HMI at `http://192.168.90.107:8080/`. Its values should be changing.
3. In Wazuh, the agents `router`, `scadalts`, `EWS` and `zeek` should be active.

Your browser has to be on a lab network, or have a route to one, to open these addresses. The dashboard also answers on the simulation's admin address. Its links to the other tools are greyed out when your browser can't reach them. To change an address, or hide a tool by making it empty, edit `/etc/grfics/dashboard-links.json` on the simulation machine.

## VirtualBox

> These steps have not been tested on VirtualBox yet. The packages themselves were tested in incus containers. Please open an issue if something doesn't work.

This section gives the exact settings for VirtualBox 7. Run the `VBoxManage` commands on the host, with the VMs shut down. On Windows it is in `C:\Program Files\Oracle\VirtualBox`.

### Create the VMs

1. Install one Ubuntu Server 22.04 VM with VirtualBox's default network settings, and copy the packages into it.
2. Shut it down and clone it once per Ubuntu machine: `router`, `simulation`, `plc`, `ews`, `hmi`, `caldera`, and optionally `wazuh` and `zeek`. Choose "Generate new MAC addresses for all network adapters".
3. For Kali, download the ready-made VirtualBox image from kali.org and name the VM `kali`.

As a starting point, give Wazuh 4 GB of memory or more, the HMI, engineering workstation, Kali and Caldera 2 GB or more each, and the others 1 GB.

### Connect the networks

Adapter 1 is the admin network, a NAT network. Adapter 2 is the lab network. VirtualBox creates the two internal networks by itself.

```
VBoxManage natnetwork add --netname grfics-admin --network "10.20.30.0/24" --enable --dhcp off

VBoxManage modifyvm router     --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-ics --nic3 intnet --intnet3 grfics-dmz
VBoxManage modifyvm simulation --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-ics
VBoxManage modifyvm plc        --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-ics
VBoxManage modifyvm ews        --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-ics
VBoxManage modifyvm hmi        --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-dmz --nic-promisc2 allow-all
VBoxManage modifyvm kali       --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-dmz
VBoxManage modifyvm caldera    --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-dmz
VBoxManage modifyvm wazuh      --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-dmz
VBoxManage modifyvm zeek       --nic1 natnetwork --nat-network1 grfics-admin --nic2 intnet --intnet2 grfics-dmz
VBoxManage modifyvm zeek       --nic3 intnet --intnet3 grfics-ics --nic-promisc3 allow-all --nic4 intnet --intnet4 grfics-dmz --nic-promisc4 allow-all
```

"Promiscuous mode: Allow All" lets Zeek's adapters 3 and 4 see all traffic on both lab networks, so no other mirroring is needed. The HMI needs it for the background noise, which includes a visiting device with its own MAC address.

### Set the addresses

Inside the VMs, adapters 1 to 4 are called `enp0s3`, `enp0s8`, `enp0s9` and `enp0s10`. In `/etc/netplan/60-grfics.yaml`, set both the admin and the lab address. This is the HMI:

```yaml
network:
  version: 2
  ethernets:
    enp0s3:
      dhcp4: false
      addresses: [10.20.30.107/24]    # same last number as the lab address
      routes: [{to: default, via: 10.20.30.1}]
    enp0s8:
      addresses: [192.168.90.107/24]
      link-local: []
      nameservers: {addresses: [192.168.90.200], search: ["~."]}
      routes: [{to: 192.168.95.0/24, via: 192.168.90.200}]
```

- The admin addresses are `10.20.30.` followed by the last number of each machine's lab address.
- **ICS machines:** swap `90` and `95` in the `enp0s8` part.
- **Router:** use this instead:

  ```yaml
  network:
    version: 2
    ethernets:
      enp0s3:
        dhcp4: false
        addresses: [10.20.30.200/24]
        routes: [{to: default, via: 10.20.30.1}]
        nameservers: {addresses: [1.1.1.1, 8.8.8.8]}   # until its package is installed
      enp0s8: {addresses: [192.168.95.200/24], link-local: []}
      enp0s9: {addresses: [192.168.90.200/24], link-local: []}
  ```
- **Zeek:** leave `enp0s9` and `enp0s10` out.
- **Kali:** run the `nmcli` commands from step 2, then:

  ```bash
  sudo nmcli connection add type ethernet con-name grfics-admin ifname eth0 autoconnect yes connection.autoconnect-priority 10 \
    ipv4.method manual ipv4.addresses 10.20.30.6/24 ipv4.gateway 10.20.30.1 ipv6.method disabled
  sudo nmcli connection up grfics-admin
  ```

Run `sudo netplan apply` on the Ubuntu machines, and add the machine names:

```bash
# on the simulation
echo "10.20.30.6 kali" | sudo tee -a /etc/hosts
# on the engineering workstation and the HMI
echo "10.20.30.45 simulation" | sudo tee -a /etc/hosts
```

Then install the packages as in step 3. Skip the mirroring part of the Zeek section.

### Use the host's browser

The host can't reach a NAT network directly, so forward a port to each tool. Apart from the dashboard and router, these are the ports the Docker version uses:

```
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "dashboard:tcp:[127.0.0.1]:8000:[10.20.30.45]:80"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "router:tcp:[127.0.0.1]:5000:[10.20.30.200]:5000"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "plc:tcp:[127.0.0.1]:8080:[10.20.30.2]:8080"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "ews:tcp:[127.0.0.1]:6080:[10.20.30.5]:6080"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "hmi:tcp:[127.0.0.1]:6081:[10.20.30.107]:8080"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "kali:tcp:[127.0.0.1]:6088:[10.20.30.6]:6080"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "caldera:tcp:[127.0.0.1]:8888:[10.20.30.250]:8888"
VBoxManage natnetwork modify --netname grfics-admin --port-forward-4 "wazuh:tcp:[127.0.0.1]:5601:[10.20.30.20]:5601"
```

To make the dashboard's links use them, put this in `/etc/grfics/dashboard-links.json` on the simulation machine:

```json
{
  "attacker": "http://localhost:6088/",
  "defender": "http://localhost:6080/",
  "caldera": "http://localhost:8888/",
  "wazuh": "http://localhost:5601/"
}
```

The dashboard is then at `http://localhost:8000`.

As in Docker, the machines can also reach each other over the admin network, which bypasses the router. Have students use the `192.168` addresses.

## Other hypervisors

Follow steps 1 to 4 with the same three networks. Two interfaces need special settings:

- **HMI, DMZ interface:** allow more than one MAC address. In VMware, accept "Forged transmits" and "Promiscuous mode"; in Hyper-V, turn on "MAC address spoofing". Otherwise the background noise's visiting device is missing.
- **Zeek, two extra interfaces:** see [Zeek](#zeek).

## incus

Containers use far less memory and disk than VMs. The commands below need Open vSwitch, which can also mirror traffic to Zeek. Run them in one shell, from this repository's root.

```bash
incus network create grfics-ics bridge.driver=openvswitch ipv4.address=none ipv6.address=none
incus network create grfics-dmz bridge.driver=openvswitch ipv4.address=none ipv6.address=none

# lab <container> <network> <address> <this network's router> <other network>
lab() {
  incus init images:ubuntu/22.04 "$1"
  incus config device add "$1" eth1 nic network="$2" name=eth1
  incus start "$1"
  incus exec "$1" -- sh -c 'until systemctl is-active -q dbus systemd-networkd 2>/dev/null; do sleep 1; done'
  incus exec "$1" -- sh -c 'cat > /etc/netplan/60-grfics.yaml && chmod 600 /etc/netplan/60-grfics.yaml && netplan apply' <<YAML
network:
  version: 2
  ethernets:
    eth1:
      addresses: [$3/24]
      link-local: []
      nameservers: {addresses: [$4], search: ["~."]}
      routes: [{to: $5, via: $4}]
YAML
}

# deb <container> <package>...
deb() {
  c=$1; shift
  for p in "$@"; do
    incus file push "$(ls -t packaging/dist/"$p"_*.deb | head -1)" "$c/root/$p.deb"
    incus exec "$c" -- sh -c "apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends /root/$p.deb" </dev/null
  done
}
```

If the host also runs Docker, Docker blocks the containers' internet access. Allow it with these commands, and repeat them after each restart of the host. They assume incus's default network, `incusbr0`:

```bash
sudo iptables -I DOCKER-USER -i incusbr0 -j ACCEPT
sudo iptables -I DOCKER-USER -o incusbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

The router comes first:

```bash
incus init images:ubuntu/22.04 router
incus config device add router eth1 nic network=grfics-ics name=eth1
incus config device add router eth2 nic network=grfics-dmz name=eth2
incus start router
incus exec router -- sh -c 'until systemctl is-active -q dbus systemd-networkd 2>/dev/null; do sleep 1; done'
incus exec router -- sh -c 'cat > /etc/netplan/60-grfics.yaml && chmod 600 /etc/netplan/60-grfics.yaml && netplan apply' <<'YAML'
network:
  version: 2
  ethernets:
    eth1: {addresses: [192.168.95.200/24], link-local: []}
    eth2: {addresses: [192.168.90.200/24], link-local: []}
YAML
deb router grfics-router
```

Then the rest. Keep the names `simulation` and `kali`: other machines look them up.

```bash
ICS="192.168.95.200 192.168.90.0/24"
DMZ="192.168.90.200 192.168.95.0/24"

lab simulation grfics-ics 192.168.95.45  $ICS && deb simulation grfics-simulation
lab plc        grfics-ics 192.168.95.2   $ICS && deb plc grfics-plc
lab ews        grfics-ics 192.168.95.5   $ICS && deb ews grfics-ews
lab hmi        grfics-dmz 192.168.90.107 $DMZ && deb hmi grfics-hmi
lab caldera    grfics-dmz 192.168.90.250 $DMZ && deb caldera grfics-caldera

# Optional: Wazuh and Zeek
lab wazuh grfics-dmz 192.168.90.20 $DMZ && deb wazuh grfics-wazuh-repo grfics-wazuh
lab zeek  grfics-dmz 192.168.90.30 $DMZ
incus config device add zeek mirror-ics nic nictype=p2p name=eth2 host_name=zeek-ics
incus config device add zeek mirror-dmz nic nictype=p2p name=eth3 host_name=zeek-dmz
deb zeek grfics-zeek
for c in router hmi ews zeek; do deb $c grfics-wazuh-repo grfics-wazuh-agent; done
sudo packaging/incus/enable-mirror.sh
```

Restarting the Zeek container keeps the mirror. If its traffic stops, for example after restarting the host, run `enable-mirror.sh` again. `disable-mirror.sh` turns it off.

Kali's image sets up its network differently:

```bash
incus init images:kali kali
incus config device add kali eth1 nic network=grfics-dmz name=eth1
incus start kali
incus exec kali -- sh -c 'cat > /etc/network/interfaces.d/lab.cfg' <<'CFG'
auto eth1
iface eth1 inet static
    address 192.168.90.6/24
    up ip route add 192.168.95.0/24 via 192.168.90.200
CFG
incus exec kali -- sh -c 'echo "supersede domain-name-servers 192.168.90.200;" >> /etc/dhcp/dhclient.conf'
incus restart kali
incus exec kali -- sh -c 'until getent hosts http.kali.org >/dev/null; do sleep 1; done'
deb kali grfics-kali
# Nothing here uses these, and waiting for them delays every start by minutes
incus exec kali -- systemctl disable NetworkManager-wait-online.service systemd-networkd-wait-online.service
```

## Updating and removing

Install a newer package the same way. Settings, uploaded PLC programs and student files are kept.

If a new release changes a default file that you edited, such as the Wazuh rules, `apt` asks which version to use. Choose to keep yours if you're not sure; the new one is saved next to it, ending in `.ucf-dist` or `.dpkg-dist`. With `DEBIAN_FRONTEND=noninteractive`, add `-o Dpkg::Options::=--force-confold` to always keep yours.

The HMI's screens and data points are only loaded on the first install, so an update doesn't change them.

To remove one, run `sudo apt remove grfics-hmi`, for example. `apt purge` also deletes the PLC's programs or Caldera's data.
