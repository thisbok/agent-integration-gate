# 게이트 실행

사람을 위한 게이트 실행 안내입니다. 규칙 자체(범위, 통과 기준, 보안 검토, 예외)는 유일한 정본인 [`AGENTS.md`](../AGENTS.md) 에 있습니다. 이 페이지는 실행 방법만 보여 줍니다.

## 1. 범위 정하기

```bash
make scope C="ledger" KIND="contract schema"
```

띄울 서비스와 profile, api-test 모듈, 시나리오, 그리고 쓸 `make code-check S=...` 줄을 출력합니다. 변경 종류와 각각이 더하는 것은 `AGENTS.md` 1.1 에 있습니다.

## 2. 실행

```bash
make claim K=<key>                          # 점유. 아래 모든 명령에 K=<key> 를 붙임
echo 'MONEY_DIR=../money-<key>' >> .env.local   # 작업트리를 검증할 때만, 그리고 점유한 뒤에만
make build K=<key>                          # 앱 이미지마다 scripts/build-image.sh 를 거침
make reset K=<key>                          # 스키마가 바뀌었을 때. 아니면 make up
make code-check K=<key> S="<services>"      # 떠 있는 컨테이너가 지금 커밋인가?
make smoke K=<key>                          # 테스트 타깃은 먼저 code-check 를 돌리고 FAIL 이면 거부함
make api-test K=<key> ARGS="--module <module>"
make api-scenarios K=<key> S="<scenarios>"
make gate-record K=<key>                    # 떠 있는 각 커밋의 트리에 통과를 기록
make release K=<key>                        # 해제하고 컨테이너를 멈춤. 남은 *_DIR 줄을 알려 줌
```

그다음 작업트리마다 다음을 돌립니다.

```bash
make prepush W=../money-<key> T=develop TEST=1
```

## 3. 결과 읽기

- 통과 기준은 `AGENTS.md` 1.2 에 있습니다. 새 FAIL 은 기준 결과 `report/baseline-<target>.md` 에서 통과하는 것입니다. 기준 결과는 대상 브랜치에서 같은 명령을 돌려 만듭니다.
- 실패하면 원인을 고치고 다시 돌립니다. 고칠 수 없으면 `issue:` 로 고정하고(`docs/TEST-MODEL.md` 3절), PR 에 적고, 담당자에게 알립니다.
- `make prepush` 가 `no gate record` 를 보고하면, push 하려는 커밋이 게이트를 돌린 커밋이 아닙니다. 이 커밋에서 게이트를 다시 돌립니다.

## 4. pre-push hook 을 한 번 설치하기

```bash
make install-hook W=../money          # 저장소마다 한 번. 모든 작업트리에 적용됨
git -C ../money config gate.target develop
```

그 뒤로는 `git push` 가 push 직전 점검을 돌리므로, 게이트 기록 없는 push 는 에이전트든 사람이든 실패합니다.

## 5. PR 블록

[`templates/gate-block.md`](../templates/gate-block.md) 를 PR 설명 끝에 붙입니다. 빈칸이 있는 블록은 리뷰어가 승인하지 않습니다.
