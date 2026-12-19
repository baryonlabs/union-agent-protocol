# 업스트림 라이선스와 이 저장소의 라이선스

확인일 2026-12-19. `upstream/` 아래 submodule의 고정 커밋에 있는 LICENSE 파일을 직접 읽었다.

## 업스트림

| 프로토콜 | 저장소 | 라이선스 | 비고 |
|---|---|---|---|
| MCP | modelcontextprotocol/modelcontextprotocol | Apache-2.0 (전환 중) | MIT→Apache-2.0 전환 중. 새 코드·명세 기여는 Apache-2.0, 명세 외 문서는 CC-BY-4.0, 재허가에 동의하지 않은 옛 기여는 MIT로 남는다. GitHub는 `NOASSERTION`으로 표시. |
| A2A | a2aproject/A2A | Apache-2.0 | 리눅스 재단 프로젝트. |
| AG-UI | ag-ui-protocol/ag-ui | MIT | |
| A2UI | a2ui-project/a2ui | Apache-2.0 | 기여에 Google CLA 필요. |
| UCP | Universal-Commerce-Protocol/ucp | Apache-2.0 | |
| AP2 | google-agentic-commerce/AP2 | Apache-2.0 | 기여에 Google CLA 필요. |
| Poppy | personal-agent-protocol/personal-agent-protocol | Apache-2.0 | "Personal Agent Protocol"·"Poppy" 이름, 로고, 사이트 디자인은 라이선스에서 제외. PR을 받지 않고 이슈로 기여. |
| AI Catalog | Agent-Card/ai-catalog | Apache-2.0 / CC-BY-4.0 | 코드는 Apache-2.0, 명세·문서는 CC-BY-4.0. |
| MCP Server Card 확장 | modelcontextprotocol/ext-server-card | Apache-2.0 | |
| (참고) agentgateway | agentgateway/agentgateway | Apache-2.0 | submodule로 넣지 않음(프로토콜이 아니라 구현). |

## 이 저장소에 미치는 영향

- 이 저장소는 업스트림 코드를 **복사하지 않고** submodule 포인터(커밋 해시)만 가진다. 그래서 업스트림 라이선스가 이 저장소 코드에 전파되지 않는다. 각 업스트림 내용은 각자의 라이선스를 따른다.
- 코어 코드는 명세를 읽고 새로 작성한다. 명세의 예시 JSON이나 스키마 조각을 코드·테스트에 옮겨 쓸 때는 출처를 주석에 남긴다(Apache-2.0 §4, MIT 고지 의무).
- 앞으로 업스트림 SDK를 의존성으로 쓰게 되면(예: 생성된 스키마 타입), MIT와 Apache-2.0 모두 Apache-2.0 프로젝트에 넣을 수 있다. CC-BY-4.0 문서를 옮겨 싣는 경우에만 저작자 표시가 따로 필요하다.
- 이름: Poppy 이름은 라이선스 대상이 아니므로 "Poppy 호환" 같은 표현은 프로토콜을 가리키는 설명으로만 쓰고, 제품명·로고로 쓰지 않는다.

## 추천: Apache-2.0

| 후보 | 장점 | 단점 |
|---|---|---|
| **Apache-2.0 (추천)** | 업스트림 9개 중 7개가 Apache-2.0이고(AI Catalog 코드 포함)(MCP도 Apache-2.0로 옮기는 중). 명시적 특허 허여와 특허 소송 시 종료 조항이 있어 결제(AP2)·인증 코드를 기업이 쓰기 쉽다. llm-os도 Apache-2.0이다. 업스트림에 코드 제안을 보낼 때 라이선스 장벽이 없다. | NOTICE 파일 관리, 변경 고지 의무가 MIT보다 조금 무겁다. |
| MIT | 가장 짧고 단순하다. AG-UI와 같다. | 특허 조항이 없다. 대부분의 업스트림과 맞지 않는다. |
| MPL-2.0 / AGPL 등 카피레프트 | 게이트웨이 개선분을 돌려받기 쉽다. | 업스트림 생태계(모두 허용형)와 어긋나고, llm-os 같은 소비자나 기업 도입을 막는다. 이 저장소의 목적(업스트림에 개선 제안)과도 맞지 않는다. |

이 PR에는 Apache-2.0 `LICENSE`와 `NOTICE`를 추천안으로 넣었다. **최종 결정은 주인이 한다.** 다른 라이선스로 정하면 `LICENSE`, `NOTICE`, `mix.exs`의 `package.licenses`를 함께 바꾼다.
