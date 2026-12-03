#!/usr/bin/env bash
# Installs the lab prerequisites on Linux or WSL2 (Ubuntu/Debian, Fedora/RHEL).
# Every tool is checked first and installed only if it is missing.
#
#   scripts/install-prereqs.sh            # jq + Ansible (+ kubernetes.core) + lab CLIs
#   scripts/install-prereqs.sh --minimal  # jq + Ansible only
#
# Ansible goes into a Python venv (~/.venvs/ansible) to avoid the
# "externally-managed-environment" error of recent distributions, and its
# commands are linked into ~/.local/bin.
set -euo pipefail

MINIMAL=false
[[ "${1:-}" == "--minimal" ]] && MINIMAL=true

VENV="${HOME}/.venvs/ansible"
BIN="${HOME}/.local/bin"
TF_VERSION="${TF_VERSION:-1.10.5}"
mkdir -p "${BIN}"
export PATH="${BIN}:${PATH}"

ok()   { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
info() { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

SUDO=""
[[ ${EUID} -ne 0 ]] && SUDO="sudo"

if have apt-get; then
  PM=apt
elif have dnf; then
  PM=dnf
else
  die "unsupported distribution: apt-get or dnf required"
fi

APT_UPDATED=false
pkg_install() {
  if [[ ${PM} == apt ]]; then
    if ! ${APT_UPDATED}; then ${SUDO} apt-get update -y -q; APT_UPDATED=true; fi
    ${SUDO} DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$@"
  else
    ${SUDO} dnf install -y -q "$@"
  fi
}

case "$(uname -m)" in
  x86_64)  ARCH=amd64; AWS_ARCH=x86_64 ;;
  aarch64) ARCH=arm64; AWS_ARCH=aarch64 ;;
  *) die "unsupported CPU architecture $(uname -m)" ;;
esac

grep -qi microsoft /proc/version 2>/dev/null && info "WSL detected"

# ---------- base tools ----------
for t in curl unzip tar; do
  have "$t" || pkg_install "$t"
done

# ---------- jq ----------
if have jq; then ok "jq $(jq --version)"; else info "installing jq"; pkg_install jq; ok "jq $(jq --version)"; fi

# ---------- Ansible + kubernetes client + kubernetes.core ----------
if ! have python3; then pkg_install python3; fi
if ! python3 -c 'import venv, ensurepip' >/dev/null 2>&1; then
  if [[ ${PM} == apt ]]; then pkg_install python3-venv python3-pip; else pkg_install python3-pip; fi
fi

if [[ -x "${VENV}/bin/ansible-playbook" ]]; then
  ok "ansible $("${VENV}/bin/ansible" --version | head -1)"
elif have ansible-playbook; then
  ok "ansible already on PATH ($(command -v ansible-playbook)), venv not created"
  VENV=""
else
  info "installing ansible-core in ${VENV}"
  python3 -m venv "${VENV}"
  "${VENV}/bin/pip" install -q --upgrade pip
  "${VENV}/bin/pip" install -q "ansible-core>=2.16" kubernetes
  ok "ansible $("${VENV}/bin/ansible" --version | head -1)"
fi

if [[ -n "${VENV}" ]]; then
  for c in ansible ansible-playbook ansible-galaxy ansible-inventory; do
    ln -sf "${VENV}/bin/${c}" "${BIN}/${c}"
  done
  "${VENV}/bin/python" -c 'import kubernetes' 2>/dev/null || "${VENV}/bin/pip" install -q kubernetes
fi

# The Python used by Ansible must have the kubernetes client.
ANSIBLE_PY="$(ansible --version | sed -n 's/.*python version = .*(\(.*\))$/\1/p')"
ANSIBLE_PY="${ANSIBLE_PY:-python3}"
if ! "${ANSIBLE_PY}" -c 'import kubernetes' 2>/dev/null; then
  info "installing the python kubernetes client for ${ANSIBLE_PY}"
  "${ANSIBLE_PY}" -m pip install -q kubernetes 2>/dev/null \
    || "${ANSIBLE_PY}" -m pip install -q --user kubernetes 2>/dev/null \
    || die "cannot add the kubernetes module to ${ANSIBLE_PY} (system Ansible). Remove the system ansible package and re-run this script: it will create a venv."
fi
ok "python kubernetes client"

if ansible-galaxy collection list kubernetes.core 2>/dev/null | grep -q kubernetes.core; then
  ok "collection kubernetes.core"
else
  info "installing collection kubernetes.core"
  ansible-galaxy collection install -r "$(dirname "$0")/../ansible/requirements.yml"
  ok "collection kubernetes.core"
fi

if ${MINIMAL}; then
  ok "minimal install done (jq + ansible)"
  exit 0
fi

# ---------- Terraform ----------
if have terraform; then
  ok "terraform $(terraform version -json | jq -r .terraform_version)"
else
  info "installing terraform ${TF_VERSION}"
  tmp="$(mktemp -d)"
  curl -fsSLo "${tmp}/tf.zip" "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_${ARCH}.zip"
  unzip -q -o "${tmp}/tf.zip" -d "${BIN}" terraform
  rm -rf "${tmp}"
  ok "terraform ${TF_VERSION}"
fi

# ---------- AWS CLI v2 ----------
if have aws; then
  ok "$(aws --version 2>&1 | cut -d' ' -f1)"
else
  info "installing AWS CLI v2"
  tmp="$(mktemp -d)"
  curl -fsSLo "${tmp}/awscli.zip" "https://awscli.amazonaws.com/awscli-exe-linux-${AWS_ARCH}.zip"
  unzip -q "${tmp}/awscli.zip" -d "${tmp}"
  "${tmp}/aws/install" --install-dir "${HOME}/.local/aws-cli" --bin-dir "${BIN}" --update
  rm -rf "${tmp}"
  ok "$(aws --version 2>&1 | cut -d' ' -f1)"
fi

# ---------- rosa and oc ----------
MIRROR="https://mirror.openshift.com/pub/openshift-v4/clients"
if have rosa; then
  ok "rosa $(rosa version 2>/dev/null | head -1)"
else
  info "installing rosa CLI"
  curl -fsSL "${MIRROR}/rosa/latest/rosa-linux.tar.gz" | tar -xz -C "${BIN}" rosa
  ok "rosa installed"
fi

if have oc; then
  ok "oc $(oc version --client 2>/dev/null | head -1)"
else
  info "installing oc CLI"
  oc_arch=""; [[ ${ARCH} == arm64 ]] && oc_arch="-arm64"
  curl -fsSL "${MIRROR}/ocp/stable/openshift-client-linux${oc_arch}.tar.gz" | tar -xz -C "${BIN}" oc kubectl
  ok "oc installed"
fi

# ---------- container engine ----------
if have podman || have docker; then
  ok "container engine: $(command -v podman || command -v docker)"
else
  info "installing podman"
  pkg_install podman
  ok "podman installed"
fi

case ":${PATH}:" in
  *":${HOME}/.local/bin:"*) ;;
  *) info "add ~/.local/bin to your PATH: echo 'export PATH=\$HOME/.local/bin:\$PATH' >> ~/.bashrc" ;;
esac
ok "all prerequisites installed. Next: ./scripts/00-check-prereqs.sh"
