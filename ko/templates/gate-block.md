## 검증 게이트
- 변경 서비스:
- 함께 검증한 서비스: (make scope 출력)
- 통합 테스트: code-check FAIL __ / smoke PASS __ / api-test PASS __ ISSUE __ SKIP __ / scenarios PASS __ ISSUE __ (돌린 것: __)
- 기준 결과 대비 새 FAIL: __, issue 고정 추가: __, 재실행: __
- 게이트 기록: 트리 __
- 보안 검토: 비밀값 __, 보안 리뷰 __, 의존성 __
- 생략한 항목과 이유:
- 승인받은 예외:

<!-- 채운 예
## 검증 게이트
- 변경 서비스: ledger
- 함께 검증한 서비스: payment-adapter, web-api, notify-worker, auth-service (호출, 큐 공유, 로그인 시나리오)
- 통합 테스트: code-check FAIL 0 / smoke PASS 180 / api-test PASS 791 ISSUE 12 SKIP 10 / scenarios PASS 4 ISSUE 1 (돌린 것: deposit login mq_consumers withdraw)
- 기준 결과 대비 새 FAIL: 0, issue 고정 추가: 없음, 재실행: 없음
- 게이트 기록: 트리 3f2a9c1d0
- 보안 검토: 비밀값 없음, 보안 리뷰 지적 0, 의존성 변경 없음
- 생략한 항목과 이유: 없음
- 승인받은 예외: 없음
-->
