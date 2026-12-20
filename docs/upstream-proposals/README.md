# 업스트림 제안 모음

구현하며 찾은 명세 빈틈·모호함·최적화 거리를 근거와 함께 쌓는 곳이다. 업스트림에 실제로 올리는 것(이슈, PR, MCP SEP)은 **주인 승인 뒤**에 한다. 올릴 때 그대로 쓸 수 있도록 본문은 영어로 쓴다.

각 항목의 상태:

- `draft` — 근거를 모았고, 올리기 전 업스트림의 열린 이슈·PR·토론에서 중복을 찾아봐야 한다.
- `ready` — 중복 확인 끝, 주인 승인 대기.
- `filed` — 올림(링크).
- `dropped` — 이유와 함께 접음.

| 파일 | 항목 | 상태 |
|---|---|---|
| [mcp.md](mcp.md) | MCP-1 되돌릴 수 있음(reversibility) 힌트, MCP-2 레거시 프로브 세션 정리, MCP-3 서버 쪽 사용자 확인 힌트와 서명된 확인 기록 | draft |
| [a2a.md](a2a.md) | A2A-1 AgentSkill 입력·출력 스키마, A2A-2 AgentSkill 부작용 힌트, A2A-3 웹훅을 못 여는 클라이언트(모바일)의 작업 갱신 | draft |
| [ag-ui.md](ag-ui.md) | AGUI-1 interrupt 핵심 reason `auth_required` | draft |
| [poppy.md](poppy.md) | POPPY-1 README 버전 표기, POPPY-2 scope_hints ↔ MCP 힌트 대응표 | draft |
| [ai-catalog.md](ai-catalog.md) | AIC-1 Poppy·UCP 문서 타입, AIC-2 모바일 앱 기능 카드 타입 | draft |
| [a2ui.md](a2ui.md) | A2UI-1 명세 버전 태그 | draft |
| [ucp.md](ucp.md) | 아직 없음 | — |
| [ap2.md](ap2.md) | 아직 없음 | — |

주인이 직접 올릴 제출 초안(영어 본문, 한국어 요약, 올릴 곳·기여 규칙·근거 링크)은 [drafts/](drafts/README.md)에 있다. MCP #3589 댓글, Erlang/OTP `:httpc` 버그 리포트, AG-UI `auth_required` 제안이다. 아직 아무것도 게시하지 않았다.

근거의 파일 경로는 `upstream/<protocol>/` 아래 고정 커밋 기준이다(`upstream/manifest.tsv`, `git submodule status`).
