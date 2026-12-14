#!/usr/bin/env bash
# infra/setup-app.sh — petclinic 앱 준비(DB·Secret)와 ArgoCD 등록 (aks-test-12)
#
# 하는 일 (AKS가 Private 클러스터라 모두 az aks command invoke로 클러스터 안에서 실행):
#   1. PostgreSQL에 앱 전용 계정 petclinic + DB petclinic 만들기(이미 있으면 건너뜀) — 관리자 ecoadmin으로 접속
#   2. petclinic 네임스페이스와 Secret demo-db(host·port·database·username·password) 만들기 — deploy/deployment.yaml이 읽음
#   3. ArgoCD에 Application(argocd/application.yaml) 등록 → 이후 Git의 deploy/ 가 바뀌면 자동 배포
#
# 사용: 저장소 루트에서  bash infra/setup-app.sh   (Azure Cloud Shell Bash)
# 비밀번호는 실행할 때 입력받는다(화면에 안 보임). 대화·Git·파일에 적지 않는다.
# 참고: 입력한 비밀번호는 command invoke로 클러스터에 전달되며, 잠깐 뜨는 psql Pod는 끝나면 지워진다.
set -euo pipefail

AKS=seong-prd-aks-app-01
PG=seong-prd-pg-db-01-ef17
DB_ADMIN=ecoadmin
APP_DB=petclinic
APP_USER=petclinic
NS=petclinic

read -r -p "리소스 그룹 [rg-seongmin-test]: " RG; RG=${RG:-rg-seongmin-test}
[[ -f argocd/application.yaml ]] || { echo "저장소 루트(argocd/application.yaml 이 있는 곳)에서 실행하세요"; exit 1; }
FQDN="$(az postgres flexible-server show -g "$RG" -n "$PG" --query fullyQualifiedDomainName -o tsv)"
echo "DB 서버: $FQDN"
read -r -s -p "DB 관리자($DB_ADMIN) 비밀번호: " ADMIN_PW; echo
read -r -s -p "새 앱 계정($APP_USER) 비밀번호(정할 값): " APP_PW; echo
[[ -n "$ADMIN_PW" && -n "$APP_PW" ]] || { echo "비밀번호가 비어 있습니다"; exit 1; }
q() { printf %q "$1"; }   # 비밀번호에 특수문자가 있어도 원격 셸에서 깨지지 않게
invoke() { az aks command invoke -g "$RG" -n "$AKS" --query logs -o tsv "$@"; }

echo; echo "== 1. 앱 계정·DB 만들기"
SQL="$(mktemp --suffix=.sql)"; trap 'rm -f "$SQL"' EXIT
cat > "$SQL" <<EOSQL
\set ON_ERROR_STOP on
\set apppw \`printenv APP_PW\`
SELECT format('CREATE ROLE $APP_USER LOGIN PASSWORD %L', :'apppw') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$APP_USER')\gexec
SELECT format('ALTER ROLE $APP_USER PASSWORD %L', :'apppw')\gexec
SELECT 'CREATE DATABASE $APP_DB' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$APP_DB')\gexec
GRANT ALL PRIVILEGES ON DATABASE $APP_DB TO $APP_USER;
\c $APP_DB
GRANT ALL ON SCHEMA public TO $APP_USER;
SELECT 'OK: ' || current_database() AS result;
EOSQL
invoke --file "$SQL" --command "kubectl run pgsetup-\$RANDOM --rm -i --restart=Never --image=postgres:16 --env=PGPASSWORD=$(q "$ADMIN_PW") --env=APP_PW=$(q "$APP_PW") -- psql 'host=$FQDN port=5432 dbname=postgres user=$DB_ADMIN sslmode=require' < $(basename "$SQL")"

echo; echo "== 2. 네임스페이스·Secret demo-db"
invoke --command "kubectl create namespace $NS --dry-run=client -o yaml | kubectl apply -f - && kubectl -n $NS create secret generic demo-db --from-literal=host=$FQDN --from-literal=port=5432 --from-literal=database=$APP_DB --from-literal=username=$APP_USER --from-literal=password=$(q "$APP_PW") --dry-run=client -o yaml | kubectl apply -f -"
unset ADMIN_PW APP_PW

echo; echo "== 3. ArgoCD Application 등록"
invoke --file argocd/application.yaml --command "kubectl apply -f application.yaml"

echo; echo "== 4. 상태"
invoke --command "kubectl get applications -n argocd; kubectl get pods -n $NS"
echo
echo "완료. 첫 CI(GitHub Actions)가 이미지를 올리기 전에는 Pod가 이미지 받기 대기(ImagePullBackOff)일 수 있습니다 — 정상입니다."
