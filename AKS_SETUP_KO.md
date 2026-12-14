# aks-test-12 환경에 petclinic 자동 배포 연결하기

원본: <https://github.com/levimodeon/spring-petclinic> (Apache License 2.0 — `LICENSE.txt` 유지).
이 저장소: <https://github.com/SeoSeongMin/spring-petclinic> (공개).

## 흐름

1. 코드를 `main`에 push → GitHub Actions(`ci-cd.yaml`)가 **VNet 안 러너 VM**에서 이미지를 빌드해 ACR에 올린다.
2. Actions가 `deploy/kustomization.yaml`의 이미지 태그를 커밋한다.
3. ArgoCD가 그 커밋을 보고 AKS `petclinic` 네임스페이스에 배포한다.
4. Application Gateway(AGIC)가 Ingress로 외부에 노출한다.

## 원본에서 바꾼 것

| 파일 | 변경 |
|---|---|
| `deploy/kustomization.yaml` | 이미지 주소를 이 환경 ACR `seongprdacrshared01ef17.azurecr.io/springpetclinic`로 |
| `argocd/application.yaml` | 새 파일 — ArgoCD가 `deploy/`를 자동 동기화 |
| `infra/runner-vm.sh` | 새 파일 — VNet 안 GitHub 러너 VM |
| `infra/setup-app.sh` | 새 파일 — DB 계정·Secret·ArgoCD 등록 |

## 순서

### 1. 이 폴더를 GitHub에 올리기 (내 PC)

```bash
cd outputs/petclinic-aks-test-12
git init -b main
git add .
git commit -m "petclinic: aks-test-12 환경 연결(ACR·ArgoCD·러너)"
git remote add origin https://github.com/SeoSeongMin/spring-petclinic.git
git push -u origin main
```

첫 push에도 Actions가 돌지만 러너가 아직 없어 대기한다. 러너를 만든 뒤 Actions 탭에서 다시 실행하거나 4단계에서 수동 실행한다.

### 2. GitHub 저장소 설정

- Settings → Secrets and variables → Actions → **Variables** 탭에 추가
  - `ACR_NAME` = `seongprdacrshared01ef17`
  - `IMAGE_REPO` = `springpetclinic`
- Settings → Actions → General → Workflow permissions → **Read and write permissions** (태그 커밋용)

### 3. 러너 VM 만들기 (Azure Cloud Shell Bash, 저장소를 clone한 폴더에서)

```bash
git clone https://github.com/SeoSeongMin/spring-petclinic.git && cd spring-petclinic
bash infra/runner-vm.sh            # 먼저 DRY-RUN으로 명령 확인
bash infra/runner-vm.sh --apply    # 실제 생성 — 러너 등록 토큰을 이때 입력
```

러너 등록 토큰: 저장소 Settings → Actions → Runners → **New self-hosted runner** → Linux 화면의 `--token` 값(1시간 유효).
끝나면 Runners 목록에 `vm-seong-prd-runner`(Idle)가 보인다.

### 4. 앱 준비·ArgoCD 등록 (Cloud Shell, 같은 폴더)

```bash
bash infra/setup-app.sh
```

DB 관리자(`ecoadmin`) 비밀번호와 새 앱 계정(`petclinic`) 비밀번호를 입력한다.

### 5. 첫 빌드

GitHub → Actions → `ci-cd` → **Run workflow**. 끝나면 `deploy/kustomization.yaml` 태그가 커밋되고 ArgoCD가 배포한다.

확인:

```bash
az aks command invoke -g rg-seongmin-test -n seong-prd-aks-app-01 --command "kubectl get applications -n argocd; kubectl get pods,ingress -n petclinic"
```

Ingress의 ADDRESS(Application Gateway 공용 IP)로 `http://<IP>/` 에 접속하면 petclinic 화면이 나온다.

## 주의

- 러너 VM·공용 IP는 ECO 견적에 없는 리소스다(VM 월 비용 추가).
- ArgoCD가 `argocd`가 아닌 네임스페이스에 설치돼 있으면 `argocd/application.yaml`의 `metadata.namespace`를 바꾼다.
- 비밀번호·토큰은 Git·대화에 넣지 않는다. 스크립트가 실행할 때 입력받는다.
