# 자기 프로젝트에 붙이기

## 1. 폴더 배치

```text
<workspace>/
  CLAUDE.md                     <- 한 줄: "@agent-integration-gate/AGENTS.md"
  agent-integration-gate/       <- 이 저장소 (또는 이것을 고친 사내 fork)
  <service repo A>/             <- 원본 체크아웃. 통합 환경이 여기를 가리킴
  <service repo A>-<key>/       <- 티켓 작업트리
```

에이전트는 작업 폴더와 그 위 폴더의 `CLAUDE.md`(Codex 등은 `AGENTS.md`)를 읽습니다. 규칙은 복사하지 않고 불러옵니다. 그래야 `git pull` 로 최신 상태를 유지합니다.

## 2. 채울 것

| 순서 | 파일 | 내용 |
| --- | --- | --- |
| 1 | `.env` (`.env.example` 복사) | `IT_PROJECT`, 서비스 저장소마다 `*_DIR` 하나 |
| 2 | `docker-compose.yml` | 미들웨어(DB·큐·캐시), 대역(WireMock·LocalStack), 앱. 앱 이미지는 `$IT_PROJECT/<app>:local`, 묶음은 compose profile |
| 3 | `make build` | 앱마다 `scripts/build-image.sh <app> $<X>_DIR` 를 돌립니다. 기본으로 `git archive HEAD` 에서 이미지를 빌드하므로 Dockerfile 이 산출물을 직접 빌드합니다(multi-stage). Dockerfile 이 docker 밖에서 빌드한 산출물을 복사한다면, HEAD 에서 그 산출물을 빌드한 직후 `IT_BUILD_CONTEXT=worktree` 와 `IT_ARTIFACT_FRESH=1` 을 설정합니다 |
| 4 | `services.json` (`services.example.json` 복사) | 서비스마다 repo, profile, calls(호출하는 쪽은 자동 계산), shares, scenarios, tags. **이 연결표가 게이트 범위의 정본** |
| 5 | `Makefile` 의 "project fills in" 타깃 | build, up, reset, smoke, api-test, api-scenarios. 각각 `$(CLAIM_CHECK)` 로 시작합니다. smoke·api-test·api-scenarios 에는 `$(CODE_CHECK)` 를 남겨 둡니다. 이 줄이 있어야 다른 코드를 테스트하지 않고 거부합니다 |
| 6 | `prepush.d/*.sh` (선택) | 프로젝트 고유의 push 직전 점검. 종료 코드 0 은 ok, 10 은 WARN, 그 밖은 FAIL |
| 7 | `AGENTS.md` 1.1 의 핵심 경로 | 프로젝트가 핵심으로 보는 경로와 그 시나리오 |
| 8 | 각 서비스 저장소 | `make install-hook W=<repo>` 한 번, 그리고 `git config gate.target <branch>` |
| 9 | 실행기 | 보고서를 `report/`(또는 `IT_REPORT_DIR`)에 케이스나 단계마다 결과와 함께 한 줄씩 씁니다. 그래야 `make gate-record` 가 저장할 수 있고 기준 결과 비교가 diff 가 됩니다 |
| 10 | 비밀값 | 대역용 더미 비밀값을 쓰는 프로젝트 스크립트(예: `openssl rand` 사용). 이 저장소는 제공하지 않음 |

## 3. 순서 제안

1. smoke 부터 시작합니다. 서비스를 띄워 헬스와 연결만 확인해도 런타임 회귀를 많이 잡습니다.
2. API 목록을 추출하고 `auth` 케이스를 생성합니다. 인증 없이 열린 API 목록이 첫 수확입니다.
3. 핵심 경로(돈, 로그인) 시나리오를 한두 개 씁니다. 끝까지 가는 흐름 하나가 케이스 수백 개보다 회귀를 많이 잡습니다.
4. 나머지 케이스는 티켓이 각 API 를 건드릴 때 늘립니다.

## 4. 메모리 예산

노트북 한 대에 JVM 십여 개를 띄우면 메모리가 먼저 바닥납니다. 경험상 상한의 약 80% 를 넘으면 시간 초과로 엉뚱한 FAIL 이 나기 시작합니다.

- profile 별 메모리를 재서 적어 둡니다(`docker stats`).
- JVM 을 작은 GC(Serial GC)로 띄우고, 안 쓰는 힙을 반납하고, `MALLOC_ARENA_MAX=2` 를 주면 메모리가 크게 줄어듭니다.
- 정적 분석 서버 같은 무거운 도구는 게이트와 같이 띄우지 않습니다.
- 빌드 캐시는 계속 쌓입니다. 게이트가 돌지 않을 때 정리합니다.

## 5. 오프라인

외부망이 되는 동안 한 번에 다 합니다. 도구 확인, 저장소 clone, 의존성 캐시 채우기(온라인 빌드 한 번), 이미지 받아 보관(`docker save`), 더미 비밀값 생성, 모든 것이 빌드되고 뜨는지 확인. 그 뒤로는 `mvn -o` 나 `./gradlew --offline` 으로 빌드합니다. 받지 못한 의존성 때문에 빌드가 깨지면 에이전트는 우회하지 않고 보고합니다.

## 6. 에이전트가 hook 을 건너뛰지 못하게 하기

git hook 은 `git push` 를 막지만 `git push --no-verify` 는 hook 을 건너뜁니다. 에이전트 권한에서 이것을 금지합니다. Claude Code 라면 작업 폴더의 `.claude/settings.json` 에 다음을 둡니다.

```json
{
  "permissions": {
    "deny": ["Bash(git push --no-verify:*)", "Bash(git push * --no-verify*)", "Bash(git -c core.hooksPath*)"]
  }
}
```

## 7. 이 저장소를 정직하게 유지하기

`make test` 는 `tests/run.sh` 를 돌립니다. 버리는 git 저장소에 대한 스크립트 테스트(docker 불필요), 영어판과 한국어판의 구조 대조, 설치되어 있으면 shellcheck 를 실행합니다. `.github/workflows/ci.yml` 은 push 마다 같은 것을 돌립니다.
