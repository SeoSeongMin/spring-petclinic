#!/usr/bin/env bash
# infra/runner-vm.sh — GitHub Actions 자체 호스팅 러너 VM (aks-test-12 VNet 안)
#
# 왜 필요한가: ACR(seongprdacrshared01ef17)은 공용 네트워크가 꺼져 있어(Private Endpoint 전용) GitHub 호스팅 러너는 이미지를 올릴 수 없다.
# 그래서 같은 VNet 안의 VM에서 빌드·push 한다. 워크플로(.github/workflows/ci-cd.yaml)는 라벨 [self-hosted, azure-vnet] 러너를 찾는다.
#
# 만드는 것: 러너 서브넷(10.1.10.0/27) + NSG(인바운드 규칙 없음 = 인터넷에서 못 들어옴) + 공용 IP(나가는 용도: GitHub·Maven·Docker Hub)
#            + Ubuntu VM(Standard_B2ms, 시스템 관리 ID에 ACR push 권한) + Docker·Azure CLI·GitHub 러너(서비스로 등록)
#
# 사용:  bash infra/runner-vm.sh            # 실행할 명령만 보여 줌(DRY-RUN, Azure를 바꾸지 않음)
#        bash infra/runner-vm.sh --apply    # 실제로 만듦 (Azure Cloud Shell Bash에서)
# 필요한 값: GitHub 러너 등록 토큰 — 저장소 Settings → Actions → Runners → New self-hosted runner 화면의 --token 값(1시간 유효).
#            실행할 때 입력받는다(화면에 표시 안 함). 대화·파일에 적지 않는다.
set -euo pipefail

APPLY=0; [[ "${1:-}" == "--apply" ]] && APPLY=1
run() { echo "+ $*"; if [[ $APPLY == 1 ]]; then "$@"; fi; }

LOCATION=koreacentral
VNET=vnet-seong-prd
SUBNET=runner
SUBNET_PREFIX=10.1.10.0/27          # 기존: aks 10.1.4.0/22 · agw 10.1.8.0/24 · pe 10.1.9.0/24 와 겹치지 않음
NSG=nsg-seong-prd-runner
PIP=pip-seong-prd-runner
VM=vm-seong-prd-runner
SIZE=Standard_B2ms                  # 2 vCPU · 8GiB — Maven + Docker 빌드용
ACR=seongprdacrshared01ef17
REPO_URL=https://github.com/SeoSeongMin/spring-petclinic
TAGS="project=aks-test-12 managedBy=ECO env=PRD role=github-runner"

read -r -p "리소스 그룹 [rg-seongmin-test]: " RG; RG=${RG:-rg-seongmin-test}
VNET_RG=$RG

echo; echo "== 1. 러너 서브넷·NSG"
run az network nsg create -g "$RG" -n "$NSG" -l "$LOCATION" --tags $TAGS -o none
if ! az network vnet subnet show -g "$VNET_RG" --vnet-name "$VNET" -n "$SUBNET" -o none 2>/dev/null; then
  run az network vnet subnet create -g "$VNET_RG" --vnet-name "$VNET" -n "$SUBNET" --address-prefixes "$SUBNET_PREFIX" --network-security-group "$NSG" -o none
else
  echo "  (서브넷 $SUBNET 이미 있음 — 건너뜀)"
fi

echo; echo "== 2. 공용 IP(나가는 용도)·VM(관리 ID + ACR push 권한)"
ACR_ID="$(az acr show -n "$ACR" --query id -o tsv)"
run az network public-ip create -g "$RG" -n "$PIP" -l "$LOCATION" --sku Standard --allocation-method Static --tags $TAGS -o none
if ! az vm show -g "$RG" -n "$VM" -o none 2>/dev/null; then
  run az vm create -g "$RG" -n "$VM" -l "$LOCATION" --image Canonical:ubuntu-24_04-lts:server:latest --size "$SIZE" \
    --vnet-name "$VNET" --subnet "$SUBNET" --nsg "" --public-ip-address "$PIP" \
    --admin-username azureuser --generate-ssh-keys --os-disk-size-gb 64 \
    --assign-identity "[system]" --role AcrPush --scope "$ACR_ID" --tags $TAGS -o none
else
  echo "  (VM $VM 이미 있음 — 건너뜀)"
fi

echo; echo "== 3. VM 안에 Docker·Azure CLI·GitHub 러너 설치(az vm run-command, 5분 안팎)"
if [[ $APPLY == 1 ]]; then
  read -r -s -p "GitHub 러너 등록 토큰(화면에 안 보임): " RUNNER_TOKEN; echo
  [[ -n "$RUNNER_TOKEN" ]] || { echo "토큰이 비어 있습니다"; exit 1; }
fi
SETUP="$(mktemp)"; trap 'rm -f "$SETUP"' EXIT
cat > "$SETUP" <<'VMSCRIPT'
#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io jq curl git
systemctl enable --now docker
command -v az >/dev/null || curl -sL https://aka.ms/InstallAzureCLIDeb | bash
id runner >/dev/null 2>&1 || useradd -m -s /bin/bash runner
usermod -aG docker runner
D=/home/runner/actions-runner
if [[ ! -f $D/.runner ]]; then
  V="$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')"
  mkdir -p $D && cd $D
  curl -fsSL -o runner.tgz "https://github.com/actions/runner/releases/download/v${V}/actions-runner-linux-x64-${V}.tar.gz"
  tar xzf runner.tgz && rm runner.tgz
  ./bin/installdependencies.sh
  chown -R runner:runner $D
  sudo -u runner ./config.sh --unattended --url "__REPO__" --token "__TOKEN__" --name "__NAME__" --labels azure-vnet --work _work --replace
  ./svc.sh install runner
fi
cd $D && ./svc.sh start || true
./svc.sh status | head -5
VMSCRIPT
if [[ $APPLY == 1 ]]; then
  sed -i -e "s|__REPO__|$REPO_URL|" -e "s|__TOKEN__|$RUNNER_TOKEN|" -e "s|__NAME__|$VM|" "$SETUP"
  unset RUNNER_TOKEN
fi
run az vm run-command invoke -g "$RG" -n "$VM" --command-id RunShellScript --scripts "@$SETUP" --query "value[0].message" -o tsv

echo
if [[ $APPLY == 1 ]]; then
  echo "완료. GitHub 저장소 Settings → Actions → Runners 에 '$VM'(Idle, 라벨 self-hosted·azure-vnet)이 보이면 정상입니다."
else
  echo "DRY-RUN 끝 — 실제로 만들려면: bash $0 --apply"
fi
