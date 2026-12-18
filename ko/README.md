# agent-integration-gate

AI 코딩 에이전트(Claude Code, Codex 등)가 **백엔드 변경을 로컬 통합 환경에서 검증하고, 통과한 것만 push 하게** 만드는 규칙과 도구입니다. 모델 저장소이므로 자기 서비스에 맞게 고쳐 씁니다. 영어판: [English](../README.md).

마이크로서비스 십여 개를 고치는 에이전트에게 "테스트 돌리고 push 해"라고만 하면 이런 일이 생깁니다.

- 일부만 돌리고 "통과"라고 보고한다.
- 실패한 테스트의 기대값을 고쳐 초록으로 만든다.
- 다른 세션이 빌드한 이미지로 테스트하고 내 변경이 통과했다고 한다.
- 두 세션이 같은 환경을 동시에 써서 서로의 테스트를 끊는다.
- 게이트를 돌린 뒤 수정 커밋을 하나 더 하고, 테스트하지 않은 커밋을 push 한다.
- "한 줄 수정이라" 통합 테스트를 건너뛴다.

이 저장소는 각 실패를 규칙([`AGENTS.md`](AGENTS.md))으로 막고, 가능한 곳에서는 에이전트가 규칙을 지키리라 믿는 대신 스크립트나 git hook 으로 강제합니다. 실패와 대응의 짝은 [`docs/DESIGN.md`](docs/DESIGN.md) 에 있습니다.

## 구성

| 경로 | 내용 |
| --- | --- |
| [`AGENTS.md`](AGENTS.md) | **규칙의 유일한 정본.** 작업 폴더 `CLAUDE.md` 에서 한 줄로 불러옴 |
| [`docs/DESIGN.md`](docs/DESIGN.md) | 실패 F1~F14 와 대응, 원칙, 하지 않기로 한 것 |
| [`docs/GATE.md`](docs/GATE.md) | 게이트 실행 안내 |
| [`docs/WORKFLOW.md`](docs/WORKFLOW.md) | 티켓 흐름과 사람이 필요한 지점 |
| [`docs/TEST-MODEL.md`](docs/TEST-MODEL.md) | smoke·케이스·시나리오, `issue:` 고정, 기준 결과(baseline), 대역 |
| [`docs/ADOPTING.md`](docs/ADOPTING.md) | 자기 프로젝트에 붙이는 방법 |
| [`docs/PUBLISHING.md`](docs/PUBLISHING.md) | 공개 전 검토 |
| `scripts/claim.sh` | 점유(lease): 한 번에 한 작업만 환경을 씀. heartbeat 로 쉬고 있는 점유자를 보여 줌 |
| `scripts/build-image.sh`, `scripts/code-check.sh` | 커밋된 내용으로 출처 라벨을 붙여 이미지를 빌드. 떠 있는 컨테이너가 지금 커밋인지 대조 |
| `scripts/gate-record.sh`, `scripts/install-hook.sh` | 게이트 통과를 커밋 트리별로 기록. 기록 없는 트리를 거부하는 git pre-push hook |
| `scripts/scope.py`, `services.example.json` | 바뀐 서비스로 띄울 것과 돌릴 시나리오를 계산 |
| `scripts/prepush-check.sh` | push 직전 점검: 미커밋 변경, 대상 브랜치 앞섬, 게이트 기록, 마이그레이션 버전, 비밀값, 모듈 테스트 |
| `scripts/public-scan.sh`, `scripts/i18n-check.py` | 공개 전 검사. 영어판과 한국어판의 구조 대조 |
| `tests/run.sh` | 스크립트 테스트. `make test` 와 CI 가 돌림 |
| `templates/gate-block.md` | PR 에 붙이는 게이트 블록 |
| `examples/` | 케이스 파일과 시나리오 예시 |
| `ko/` | 모든 문서의 한국어판 |

## 빠른 시작

```bash
# 작업 폴더에서
git clone <this repository> agent-integration-gate
echo '@agent-integration-gate/AGENTS.md' >> CLAUDE.md      # 또는 @agent-integration-gate/ko/AGENTS.md
cd agent-integration-gate && cp .env.example .env && cp services.example.json services.json
make install-hook W=../money                # 서비스 저장소마다 한 번

make scope C="ledger" KIND=contract         # 무엇을 띄우고 돌릴지
make claim K=ticket-123                     # 점유
make code-check K=ticket-123                # 빌드·기동 뒤: 떠 있는 것이 내 커밋인지
make gate-record K=ticket-123               # 테스트 통과 뒤
make release K=ticket-123                   # 해제
make prepush W=../money-ticket-123 TEST=1   # push 직전 (hook 도 이것을 돌림)
```

기동·테스트 명령(`build`, `up`, `smoke`, `api-test`, `api-scenarios`)은 프로젝트마다 다릅니다. [`docs/ADOPTING.md`](docs/ADOPTING.md) 의 순서대로 `Makefile` 의 "project fills in" 부분을 고칩니다.

## 요구 사항

bash(3.2 이상), git, docker compose, python3(표준 라이브러리만). macOS 또는 Linux.

## 라이선스

MIT. [`LICENSE`](../LICENSE) 를 봅니다.
