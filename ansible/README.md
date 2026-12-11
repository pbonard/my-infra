# Ansible: the WSL k3s cluster

Sets up the Linux side of the home k3s cluster: base OS and sshd with our own roles, then k3s with
[k3s-ansible](https://github.com/k3s-io/k3s-ansible)'s roles, on the server(s) and on agents (workers), in WSL2 or on
plain Ubuntu machines. What runs in the cluster afterwards (Envoy Gateway, cert-manager, Argo CD, …) comes from
[../terraform](../terraform), and the apps from Argo CD.

| Role | From | Does |
|---|---|---|
| `base` | here | checks it's Ubuntu/Debian, `systemd=true` in `/etc/wsl.conf` (WSL only), base packages, optional full upgrade, user in `adm` |
| `sshd` | here | port 2222, authorized keys, key login only, then checks `sshd -T` agrees |
| `k3s_prep` | here | k3s waits for the Tailscale IP before it starts. For an agent: refuses a local run, reads the join token from the first server |
| `prereq` | k3s-ansible | IP forwarding, packages k3s needs |
| `k3s_server` | k3s-ansible | installs or upgrades k3s on servers, joins extra servers into embedded etcd (HA), merges the kubeconfig into the Mac's `~/.kube/config` |
| `k3s_agent` | k3s-ansible | installs or upgrades `k3s-agent` and joins it to the cluster |

Our settings for k3s-ansible are in [group_vars/k3s.yml](group_vars/k3s.yml), and each node type's k3s config in
[group_vars/k3s_servers.yml](group_vars/k3s_servers.yml) and [group_vars/k3s_agents.yml](group_vars/k3s_agents.yml):
node IP pinned to Tailscale, embedded etcd, traefik off, k3s's firewall rules off, `config.yaml` readable by root only.

## Install

Where you run Ansible (the Mac, and a new node for its first run), it needs ansible-core 2.15+, the `netaddr` Python
library and the k3s-ansible collection, pinned in [requirements.yml](requirements.yml):

```bash
# Mac
brew install ansible && "$(brew --prefix ansible)/libexec/bin/pip" install netaddr
# Ubuntu 24.04 (22.04's apt ansible is too old: use pipx install ansible-core there)
sudo apt update && sudo apt install -y ansible git python3-netaddr

ansible-galaxy collection install -r requirements.yml   # in this folder; again after bumping the version
```

## Nodes and private values

[inventory/local.yml](inventory/local.yml) and [inventory/remote.yml](inventory/remote.yml) list the same nodes: servers
under `k3s_servers`, agents under `k3s_agents`. Keep the two in step. This repo is public, so each node's IP, user and
SSH keys go in `host_vars/<node>.yml`, which is gitignored:

```bash
mkdir -p host_vars && cp host_vars.example/server.yml host_vars/server.yml   # the first server
cp host_vars.example/agent.yml  host_vars/office-pc.yml                       # an agent
```

The first server's `k3s_version` is the cluster's: every other node uses it unless its own host_vars set one.

## New server: run on the node

The Mac can't reach a new node yet (no sshd), so the first run is on the node itself.

Done by hand first:

- **WSL node**, on Windows: WSL2 with Ubuntu, Tailscale (Run unattended, key expiry off), `.wslconfig`
  (`networkingMode=mirrored`, `vmIdleTimeout=-1`), the firewall rule for TCP 2222 from `100.64.0.0/10`, no sleep,
  Autologon and the "Start WSL" task.
- **Plain Ubuntu machine**: Ubuntu installed, Tailscale installed and up in Ubuntu (key expiry off), so `node_ip`
  exists. The playbook doesn't manage a firewall: if the machine has a public IP, allow only `100.64.0.0/10`
  yourself (e.g. `ufw`), as the Windows rule does for WSL. That covers sshd (2222) and k3s (6443, 10250, flannel).

Then in the Ubuntu terminal, after the install above:

```bash
git clone https://github.com/pbonard/my-infra.git && cd my-infra/ansible
ansible-galaxy collection install -r requirements.yml
mkdir -p host_vars && cp host_vars.example/server.yml host_vars/server.yml   # then fill it in
ansible-playbook -i inventory/local.yml site.yml -K -l server
```

Always pick the node with `-l`: the playbook stops without it, since `inventory/local.yml` lists every node.

If it stops on "systemd isn't running" on WSL: `wsl --shutdown` in PowerShell, open Ubuntu again, re-run.

## Adding an agent (worker)

An agent joins the first server, so that must be set up first.

1. Put its name under `k3s_agents` in **both** inventories, e.g. `office-pc:`.
2. Create its `host_vars/office-pc.yml` from [host_vars.example/agent.yml](host_vars.example/agent.yml).
3. On the agent (the steps done by hand above, then in its Ubuntu terminal):
   `ansible-playbook -i inventory/local.yml site.yml -K -l office-pc --tags base,sshd`
4. From the Mac: `ansible-playbook -i inventory/remote.yml site.yml -K -l office-pc`

The agent's k3s runs from the Mac because it reads the join token from the first server, and only the Mac reaches
both. The playbook stops if you try it with `inventory/local.yml`.

## More servers (high availability)

List 3 (or 5) nodes under `k3s_servers`, each with its own `host_vars` from the server example: the first keeps
`k3s_version`, the others can leave it out. k3s-ansible joins the extra servers to the first one's embedded etcd,
one at a time. The playbook stops on an even number of servers: etcd needs a majority, so 2 servers survive no more
failures than 1.

Agents, the Mac's kubeconfig and joining servers all use `api_endpoint`, the first server's IP
([group_vars/k3s.yml](group_vars/k3s.yml)). Once running, agents reach every server, but if the first server is down,
kubectl and new joins fail. Point `api_endpoint` at a virtual IP or DNS name for all servers (kube-vip, a load
balancer) to remove that; it isn't set up here.

## From the Mac

```bash
cd my-infra/ansible        # with every node's host_vars/<node>.yml
ansible-playbook -i inventory/remote.yml site.yml -K --check --diff   # what would change, changes nothing
ansible-playbook -i inventory/remote.yml site.yml -K                  # apply: servers one at a time, then agents
ansible-playbook -i inventory/remote.yml site.yml -K -l office-pc     # apply, one node
ansible-playbook -i inventory/remote.yml site.yml -K --tags k3s       # only k3s (also: base, sshd)
```

`-K` asks for the Ubuntu user's sudo password.

**Kubeconfig**: when `kubectl` is installed on the Mac, `k3s_server` fetches the cluster's kubeconfig whenever it
changed on the first server (first install, certificate rotation) and merges it into `~/.kube/config` as the context
`home` (`cluster_context`), pointed at `api_endpoint`, and makes it the current context.

**Upgrade k3s**: change the first server's `k3s_version` and run `site.yml`. Servers upgrade one at a time, then
the agents follow. k3s-ansible only installs a version newer than the one running: it never downgrades.

**Upgrade the OS packages**: `-e base_upgrade=true`.

**First run on a node set up before k3s-ansible**: k3s restarts once. k3s-ansible restarts k3s when its binary,
service or config files changed since it last did, and on a node it hasn't run on before it has no record yet.
