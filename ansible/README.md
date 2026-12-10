# Ansible: the WSL k3s node

Sets up the Linux side of the home k3s node: base OS, sshd and k3s inside WSL2. What runs in the cluster afterwards
(Envoy Gateway, cert-manager, Argo CD, …) comes from [../terraform](../terraform), and the apps from Argo CD.

| Role | Does |
|---|---|
| `base` | checks it's WSL, `systemd=true` in `/etc/wsl.conf`, base packages, optional full upgrade, user in `adm` |
| `sshd` | port 2222, authorized keys, key login only, then checks `sshd -T` agrees |
| `k3s` | `/etc/rancher/k3s/config.yaml` (node IP pinned to Tailscale, embedded etcd, traefik off), a wait for the Tailscale IP before start, install or upgrade to `k3s_version` |

## Order on a new node

| Step | Where | Command | Why this order |
|---|---|---|---|
| 1 | inside WSL | `ansible-playbook -i inventory/local.yml site.yml -K` | sets up sshd and k3s. The Mac can't reach the node before this |
| 2 | on the Mac | `ansible-playbook -i inventory/remote.yml kubeconfig.yml -K` | needs sshd (to connect) and k3s (it writes `/etc/rancher/k3s/k3s.yaml`), both from step 1 |

On a node that's already set up, `kubeconfig.yml` runs on its own whenever you need a fresh copy, e.g. after k3s
rotates its certificates.

## Private values

This repo is public. The node's IP, user, SSH keys and k3s version go in `host_vars/wsl-node.yml`, which is
gitignored:

```bash
mkdir -p host_vars && cp host_vars.example/wsl-node.yml host_vars/
```

## New node: run inside WSL

The Mac can't reach a new node yet (no sshd), so the first run is on the node itself.

Done by hand first, on Windows: WSL2 with Ubuntu, Tailscale (Run unattended, key expiry off), `.wslconfig`
(`networkingMode=mirrored`, `vmIdleTimeout=-1`), the firewall rule for TCP 2222 from `100.64.0.0/10`, no sleep,
Autologon and the "Start WSL" task.

Then in the Ubuntu terminal:

```bash
sudo apt update && sudo apt install -y ansible git
git clone https://github.com/pbonard/my-infra.git && cd my-infra/ansible
mkdir -p host_vars && cp host_vars.example/wsl-node.yml host_vars/   # then fill it in
ansible-playbook -i inventory/local.yml site.yml -K
```

If it stops on "systemd isn't running yet": `wsl --shutdown` in PowerShell, open Ubuntu again, re-run.

## Afterwards: run from the Mac

```bash
brew install ansible
cd my-infra/ansible        # with the same host_vars/wsl-node.yml
ansible-playbook -i inventory/remote.yml site.yml -K --check --diff   # what would change, changes nothing
ansible-playbook -i inventory/remote.yml site.yml -K                  # apply
ansible-playbook -i inventory/remote.yml kubeconfig.yml -K            # kubeconfig to ~/.kube/wsl-node.yaml
```

`-K` asks for the WSL user's sudo password. `kubeconfig.yml` writes `~/.kube/wsl-node.yaml` and leaves
`~/.kube/config` alone: copy or merge it there yourself.

Upgrade k3s: change `k3s_version` in `host_vars/wsl-node.yml` and run `site.yml`. Upgrade the OS packages:
`-e base_upgrade=true`.
