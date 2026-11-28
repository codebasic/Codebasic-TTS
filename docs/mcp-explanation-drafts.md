# 외부 에이전트 대본 받기

앱의 **에이전트** 탭에서 기본 지시 또는 여러 사용자 지시를 선택합니다. **새 지시…**에서 이름과 본문을 로컬에 저장합니다. 저장한 지시는 이름으로 찾을 수 있고, 본문 전체를 확인하거나 복사할 수 있습니다. 연결을 허용한 세션에 직접 고른 저장본을 공유합니다.

**공유 지시 선택**에는 현재 공유 대상으로 고른 지시가 표시됩니다. 새 지시를 저장하면 편집기에 열리며, 공유하려면 목록에서 직접 선택하세요. 검색하거나 목록을 열기만 해서는 공유되지 않습니다. **저장**하기 전의 변경은 외부에 공유되지 않으며, 다른 지시를 보고 돌아와도 유지됩니다. **되돌리기**는 마지막 저장본을 다시 표시합니다. 저장한 새 버전을 공유하려면 해당 지시를 다시 선택하세요. 기본 지시의 에이전트용 수정은 앱 내 직접 생성이나 호환용 MCP 지시에 영향을 주지 않습니다.

## 서명된 로컬 도우미 (선택)

도우미 없이도 대본을 붙여넣고 편집할 수 있습니다. 지시를 선택한 경우, 연결된 도우미가 **실제로 조회한 지시의 정확한 버전**을 증명해야 대본을 받을 수 있습니다.

1. 앱에 포함된 **CodebasicAgentMCP**를 stdio 실행 명령으로 등록합니다. 보낼 데이터는 텍스트이며, 호스트 명령 외에 인자·환경 변수·별도 인증 정보가 필요하지 않습니다.
2. 에이전트가 `tts_agent_status`를 호출하면 **에이전트 연결**에 승인 요청이 표시됩니다. 해당 행의 **허용**을 누릅니다(요청은 90초 동안, 요청한 도우미가 실행 중일 때만 유지됩니다). 식별된 앱은 이후 그 앱이나 Codebasic TTS를 재시작·업데이트해도 다시 묻지 않습니다. 이미 승인한 다른 앱은 계속 받을 수 있습니다. 각 연결에서 따로 받기를 멈추거나 다시 켜고, 기억한 앱의 승인을 철회할 수 있습니다. **전체 받기 끄기**는 모든 연결의 수신과 지시 공유를 멈춥니다.
3. 지시를 선택하지 않으면 각 승인된 연결에서 일반 대본을 보낼 수 있습니다. 저장 지시를 공유할 때는 받을 앱을 지정합니다. 해당 앱은 선택한 정확한 버전을 읽고 그 버전의 증명이 담긴 대본을 제출합니다. 지시를 편집하거나 삭제하거나 선택을 풀면 기존 증명은 폐기됩니다.
4. 새로 받은 대본은 편집기에 즉시 열립니다. 이미 있던 대본은 수정 여부에 관계없이 편집기 옆 **대본 목록**에 남습니다. 목록은 최신이 위이고, 제목으로 검색하거나 접을 수 있습니다. 목록에서 제목을 검색하는 동안 도착한 대본은 보던 글을 바꾸지 않고 목록에만 추가됩니다. 접기·검색·새 도착은 어떤 대본도 닫거나 지우지 않습니다. 수정했을 때만 보이는 **받은 원문으로 되돌리기**로 해당 문서의 받은 버전을 복원할 수 있습니다. 재생은 사용자가 직접 눌러야 시작됩니다.

```toml
[mcp_servers.codebasic_tts_agent]
command = "/absolute/path/to/Codebasic TTS.app/Contents/Helpers/CodebasicAgentMCP"
```

앱의 **MCP 설정 복사** 메뉴로 현재 번들 경로가 포함된 Codex 설정이나 Claude Code 사용자 범위 등록 명령을 복사할 수 있습니다. 복사만으로 설정 파일을 바꾸거나 명령을 실행하지 않습니다. 다른 stdio MCP 클라이언트에도 같은 절대 경로를 실행 명령으로 지정하면 됩니다. 앱을 옮기거나 이름을 바꾸면 이 명령 경로만 수정하세요. 전역 에이전트 설정은 앱이 변경하지 않습니다.

- `tts_agent_status`: 앱 연결과 두 권한의 상태를 확인합니다. 지시나 대본은 읽지 않습니다.
- `get_tts_submission_guide`: 제출 형식을 돌려주는 읽기 전용 도구입니다. 어느 도구를 언제 쓰는지, 각 필드의 뜻과 한도, 예시, 결과 코드별 대처를 담습니다. 앱이 꺼져 있거나 허용 전이어도 읽을 수 있고, 지시·대본·승인 정보는 담지 않으며 아무 상태도 바꾸지 않습니다. 도구 스키마와 이 안내는 도우미 안의 한 필드 정의에서 만들어집니다.
- `submit_tts_draft`: 지시를 선택하지 않은 상태에서 `display_text`, 선택적인 `speech_text`와 `title`, `idempotency_key`를 보냅니다. 지시 선택이 활성 또는 만료·변경 대기 중이면 `instruction_required`로 거절되며 자동으로 우회하지 않습니다.
- `get_tts_instructions`: 인자 없이 호출하면 앱이 승인한 선택을 읽습니다. 정확한 `profile` ID를 지정하는 기존 호출도 지원합니다. 기존 기본 ID는 `explain`, `continue`, `normalize`입니다. 답변의 `revision`과 `body_sha256`은 정확한 버전과 UTF-8 원문을 식별합니다. 수신 증명은 도우미 내부에서만 관리됩니다.
- `submit_explanation_draft`: 읽은 `profile`과 `revision`, `display_text`, 선택적인 `speech_text`, `idempotency_key`를 보냅니다. 두 제출 도구 모두 같은 도우미 세션에서 같은 키와 내용으로 재시도하면 한 번만 열립니다. 같은 키를 다른 내용에 쓰면 거절되며, 같은 내용으로 새 문서를 열려면 새 키를 쓰세요. 접수된 대본의 재생은 사용자가 시작합니다.
- 호환용 기존 기본 지시 조회와 `speak_text`는 각각 그대로입니다. 증명 없는 이전 `mcp_tts_draft.py`는 자동 수신하지 않으며 붙여넣기를 안내합니다. 각 권한은 별개입니다.
- `title`은 대본 목록과 편집기 머리에만 보이는 이름입니다. 본문·복사·자막·합성·재생에는 들어가지 않고, **화면 글 그대로 읽기**도 본문만 읽습니다. 한 줄, 120자와 UTF-8 512바이트까지이며 넘으면 줄이지 않고 `too_large`로 거절합니다. 없거나 공백뿐이면 본문에서 공백이 아닌 첫 줄을 목록 이름으로 씁니다.
- 지시·화면 글·음성 대본은 각각 UTF-8 8 KiB(8192바이트)이고, 한 요청 프레임은 100 KiB입니다. 한도를 넘는 글은 자르지 않고 `too_large`로 거절하며 응답에 넘은 필드와 바이트 수를 담습니다. `tts_agent_status`의 `limits`에서 두 한도를 읽을 수 있습니다. 대본 수에는 한도가 없습니다. 받은 대본과 직접 쓴 글은 앱 데이터 폴더의 `drafts.sqlite`(0600)에 저장되어 앱을 다시 실행해도 목록·수정본·받은 원문이 그대로 돌아옵니다. 저장에 실패하면 새 수신만 `busy`로 거절하고 기존 글은 건드리지 않습니다. 모든 거절 응답은 `structuredContent.status`에 사유 코드를 담고, 앱의 연결 영역에도 사유가 표시됩니다. 새 대본은 분당 6개, 시간당 60개까지 받습니다. 두 한도 모두 시간이 지나면 풀리며, 받기를 직접 껐다 켜면 새로 셉니다. 같은 전송 키에 제목·본문·음성 대본이 모두 같으면 `duplicate`, 하나라도 다르면 `conflict`이며 기존 대본은 바뀌지 않습니다. 저장된 대본이 목록에 있는 동안에는 앱을 다시 실행해도 같은 답을 합니다. 목록에서 닫은 대본의 키는 에이전트마다 최근 128개까지, 앱이 실행 중인 동안만 기억합니다. 기존의 한도 초과 원문은 자르지 않으며 공유되지 않습니다.
- 열린 대본, 수신 증명, 도우미 승인 기록은 앱을 종료하면 사라집니다. 재생 후에는 기존 설정에 따라 음성 캐시·기록에 남을 수 있습니다.
- 앱이 비정상 종료되면 앱 재시작 및 다음 승인 시 이 버전이 만든 것으로 확인되고 더 이상 연결되지 않는 소켓에 한해 자동으로 복구합니다. “기존 소켓의 출처를 확인할 수 없어 그대로 두었습니다”가 보이면, 이전 **Codebasic TTS** 앱을 종료하고 새 앱에서 같은 동작을 다시 시도하세요. 계속 막히면 복사·붙여넣기를 사용하세요. 관리자가 정확한 경로가 종료된 이전 앱의 소켓임을 별도로 확인한 경우에만 그 항목을 다른 곳으로 옮길 수 있습니다. 경로 전체나 출처를 모르는 파일은 삭제하지 마세요.

## 연결 유지

**승인은 에이전트 앱 단위입니다.** 도우미를 직접 실행한 앱을 코드 서명으로 식별합니다. 식별자는 서명 팀 ID(없으면 서명 인증서)와 코드 서명 식별자(번들 ID)의 조합이며, 앱 이름·경로·PID는 쓰지 않습니다. 유효한 인증서로 강화 런타임 서명이 되어 있고 macOS 기본 구성요소(셸·시스템 인터프리터)가 아닌 앱이면, 한 번 승인한 뒤 그 앱이나 Codebasic TTS를 재시작·업데이트해도, 오래 쓰지 않아도 다시 승인하지 않습니다. 앱이 따로 등록할 것은 없습니다. 애드혹 서명이거나 서명이 없는 실행 파일, 셸(`/bin/zsh -c …`)이나 시스템 인터프리터를 거쳐 도우미를 실행하는 호스트는 앱을 구별할 수 없어 실행별로 승인합니다. 같은 서명된 런타임(예: 공용 `node`)으로 직접 실행되는 서로 다른 도구는 같은 앱으로 보입니다.

식별된 앱은 앱별 키로 새 챌린지에 응답합니다. 키는 `~/Library/Application Support/Codebasic TTS/agent-client-keys/`(폴더 0700, 파일 0600)에 저장됩니다. 키체인에 두면 자체 서명 빌드에서 앱을 다시 빌드·업데이트할 때마다 도우미가 키에 접근하지 못하기 때문입니다. Codebasic TTS는 실행 중인 상대 도우미와 호스트의 서명, 승인된 키를 확인합니다. 전체 받기와 해당 앱의 받기가 켜져 있을 때 다시 연결되고, 화면 잠금 중에는 모든 수신이 막힙니다. **잊기**를 누르면 해당 앱에 한해 진행 중인 요청과 기존 키를 거절합니다. 해당 호스트가 다시 등록하려면 해당 호스트가 직접 도우미를 `--forget-key` 인자로 실행해 자격증명을 폐기한 뒤 새 연결을 승인해야 합니다.

전송 키는 승인된 연결마다 따로 해석합니다. 등록된 앱에서 저장 문서가 남아 있으면 재시작 후에도 동일 키와 동일 제목·본문·낭독본은 중복으로 보고합니다. 임시 승인 세션을 다시 실행한 경우에는 재전송하기 전에 수신 목록을 확인하세요. 선택 지시는 사용자가 지정한 앱에만 공유하며 Codebasic TTS를 다시 실행하면 선택이 풀립니다.

## 긴 대본 보내기

터미널(PTY)을 거쳐 도우미에 쓰면 긴 줄이 잘리고 응답이 오지 않습니다. 파이프로 연결하고, 요청 하나를 UTF-8 JSON 한 줄로 끝까지 써야 합니다. `Helpers/tts_mcp_client.py`가 그렇게 보내며, 보낸 결과를 셋 중 하나로 알려 줍니다.

- `confirmed`: 앱이 이 요청에 `accepted` 또는 `duplicate`로 답했습니다.
- `rejected`: 앱·도우미·클라이언트가 거절했고 문서는 열리지 않았습니다.
- `unconfirmed`: 맞는 응답이 오지 않았습니다. 받았는지 알 수 없습니다.

`unconfirmed`는 자동으로 다시 보내지 않습니다. 같은 연결에서 같은 키와 같은 글, 새 요청 ID로 한 번만 다시 보내면 이미 받은 경우 `duplicate`가 옵니다. 출력에는 상태와 바이트 수만 있고 대본 글은 없습니다.

```sh
Helpers/tts_mcp_client.py --helper "<앱>/Contents/Helpers/CodebasicAgentMCP" status
Helpers/tts_mcp_client.py --helper "<앱>/Contents/Helpers/CodebasicAgentMCP" send --key lesson-1 --display-file summary.txt
```

## 로컬 에이전트 프리뷰

`./build.sh preview`는 안정적인 로컬 서명으로 `build/preview/Codebasic TTS Preview.app`을 만듭니다. 빌드 명령은 앱을 실행하거나 설치하지 않습니다.

프리뷰는 에이전트 작업 공간에서 대본 수신과 편집을 확인하는 용도입니다. 별도 앱 ID와 도우미 ID, `~/Library/Application Support/Codebasic TTS Preview` 및 `/private/tmp/codebasic-tts-preview-mcp-<uid>`를 사용합니다. 프리뷰에 포함된 MCP 도우미를 사용하세요. 프리뷰에서는 시스템 서비스, 전역 단축키, 기존 MCP 음성·지시 메뉴, 계정 로그인 및 음성 합성을 끕니다.

제품과 프리뷰 모두 앱·도우미의 빌드 타깃과 `LSMinimumSystemVersion`이 macOS 14.0입니다(`build.sh`의 `MIN_OS`). 소스가 macOS 14의 SwiftUI `onChange(of:initial:_:)`를 쓰므로 13은 지원하지 않습니다.

## 연결 로그로 확인

앱은 연결 판단마다 `agent` 카테고리에 `[AGENT-CONN]` 한 줄을, 대본 접수와 음성 요청마다 각각 `[AGENT-DRAFT]`, `[AGENT-SPEECH]` 한 줄을 남깁니다. 대본·지시·키는 기록하지 않습니다.

```sh
/usr/bin/log show --last 1h --info --style compact --predicate 'subsystem == "com.seongjoo.SelectedTextTTS" AND category == "agent"'
```

- `connect host=<앱 식별자|unverified> key=<키 ID 앞 12자> lookup=<trusted|unknown|revoked|host_changed> result=<상태>`: 재연결 때 앱을 알아봤는지와 결과. 승인한 앱이 재시작 후 `lookup=trusted result=ready`(또는 `receiving_only`)이면 재승인 없이 연결된 것입니다.
- `approve host=… client=… scope=<persistent|this_run> result=ok|store_failed`: 승인. `this_run`은 앱을 식별할 수 없어 이번 실행에만 허용한 경우입니다.
- `revoke host=… client=… result=ok|unsaved`: 승인 철회.
- `[AGENT-DRAFT] receipt host=… key=<키 ID 앞 12자> pid=<도우미 프로세스> result=<accepted|duplicate|conflict|busy|rate_limited|instruction_required|unproven|invalid|upgrade_required|unconfirmed|disabled> display_len=<글자 수> speech_len=<글자 수>`: 대본 접수 결과. 본문은 남기지 않고 길이만 남깁니다.
- `[AGENT-SPEECH] request pid=<요청 프로세스> result=<accepted|duplicate|conflict|busy|invalid|unconfirmed> len=<글자 수>`: 음성 소켓 요청 결과. 이 소켓은 앱별 승인이 없으므로 앱 대신 요청한 프로세스 번호를 남깁니다.

### 에이전트 탭 자동 연결 (#31)

에이전트 탭이 선택되어 있고 관리 창이 화면에 보이면 "탭이 열린" 상태입니다. 탭이 열리면 앱은 사용자가 끄지 않은 한 전체 받기를 켜고, 실행 중인 도우미에게 내용 없는 준비 신호(Darwin 알림 `<앱 ID>.agent.ready.<uid>`)를 보냅니다. 도우미는 신호를 받으면 평소의 status → hello → prove를 다시 수행하므로, 이미 승인한 앱은 도구 호출이나 클릭 없이 연결됩니다. 신호는 아무 프로세스나 보낼 수 있지만 검증을 건너뛰게 하지는 못하며, 겹친 신호는 한 번의 시도로 합쳐집니다. 처음 보는 앱은 여전히 승인을 한 번 받아야 합니다. 탭을 닫거나 창을 숨겨도 연결은 유지됩니다.

앱은 탭 열림 외에 앱 시작(받기 켜짐일 때), 화면 잠금 해제, 전체·앱별 받기 켜기, 도우미 프로세스 종료 때도 신호를 보냅니다. 도우미는 신호에 따른 시도를 앞 시도가 끝난 뒤 최소 1초 간격으로, 0~250ms 지터를 두고 합니다. 앱에 닿지 못한 도우미(`app_unavailable`, `unavailable`)는 2초부터 두 배씩 최대 5분 간격(±20%)으로 다시 시도하고, `locked`·`disabled`·`other_agent`·`approval_required`는 다음 신호를 기다리며, `revoked`·`signing_required`·`upgrade_required`에서는 도우미를 다시 시작할 때까지 멈춥니다.

승인·받기 설정은 `agent-approvals.json`에 저장하며, 페어링 소켓을 가진 앱 인스턴스만 바꿉니다. 같은 앱을 하나 더 띄우면 그 창에서는 바꿀 수 없다고 안내하고 `policy change refused reason=not_socket_owner`를 남깁니다. 소켓을 넘겨받을 때, 탭을 열 때, 도우미의 상태 확인·증명 때, 설정을 바꾸기 직전에 파일이 자신이 마지막으로 읽거나 쓴 뒤 바뀌었으면 다시 읽습니다(`policy adopt reason=external_change`). 그래서 이미 연결된 도우미에도 다른 인스턴스가 저장한 철회·끄기가 바로 적용됩니다. 파일을 쓴 직후 다시 읽어 방금 쓴 내용일 때만 그 상태를 기억하고, 아니면 다음 확인에서 다시 읽습니다.

승인을 알고 있던 상태에서 파일이 사라졌거나 읽을 수 없으면 승인 없음·받기 꺼짐으로 보고, 철회한 키는 계속 철회 상태로 둡니다. 철회는 되돌릴 수 없으므로, 이 실행이 아는 철회는 파일을 다시 읽을 때마다 그 위에 다시 적용합니다. 철회 전에 만든 옛 사본이 되돌아와도 철회한 앱은 다시 연결되지 않고, 앱은 철회를 넣어 파일을 다시 저장합니다. 읽을 수 없는 파일은 앱이 덮어쓰지 않고 탭에 안내하며, 다시 읽히면 그 내용을 채택합니다. 이때 끊긴 도우미는 철회로 보지 않고 다시 신호를 받습니다. 저장하지 못한 사용자의 거부(전체 받기 끄기, 앱별 받기 끄기, 승인 철회)는 이 인스턴스에서 바로 적용되고, 파일을 다시 읽을 때 그 내용 위에 다시 적용해 저장합니다. 파일을 읽을 수 없는 동안 사용자가 전체 받기를 켜면 승인 목록을 비운 새 설정으로 파일을 바꿉니다. 화면 잠금과 콘솔 사용자 전환은 따로 추적해 둘 다 풀렸을 때만 받기를 다시 엽니다.

이전 빌드(#13 통합 브랜치, 배포된 적 없음)는 `agent-clients.json`을 썼습니다. 이 파일은 가져오지 않으므로 그 빌드에서 승인한 앱은 한 번 다시 승인해야 하며, 이전 빌드를 함께 띄워도 서로 다른 파일을 써서 철회나 끄기가 되살아나지 않습니다. 저장하지 못한 거부는 다음 확인(도우미 상태 확인, 탭 열기, 설정 변경) 때 다시 저장을 시도합니다. 읽을 수 없는 파일을 이번 클릭에서 처음 발견했다면 받기를 켜지 않고 먼저 안내하며, 다시 켜야 빈 목록으로 바꿉니다.

사용자가 `전체 받기 끄기`를 누르면 그 선택(`receiptChoice=off`)이 저장되어, 탭을 열어도 다시 켜지지 않습니다. 이 기능 이전 버전에서 받기가 꺼진 채 저장된 파일도 같은 이유로 꺼진 채 두고, 사용자가 받기를 켜거나 끌 때까지 탭에 안내합니다.

앱과 도우미는 같은 subsystem에 다음 줄을 남깁니다(도우미 줄도 같은 명령으로 모입니다).

- `presence state=open|closed tab=<n> window=visible|hidden`: 탭 열림 상태.
- `receipt choice=auto|off set=on|off reason=tab_open|user`, `receipt choice=… skip reason=user_off|migration|locked|policy_unreadable`: 받기를 켰거나 켜지 않은 이유.
- `ready post reason=launch|configure|tab_open|unlock|receipt_on|resume|binding_drop|policy_readable seq=<n> result=ok`: 준비 신호.
- `presence no_session after_ms=<ms>`: 탭을 연 뒤 접속한 도우미가 없음.
- `helper attempt trigger=initialized|ready|retry key=<키 ID 앞 12자> result=<상태>`: 도우미가 스스로 시도한 결과. 이어서 `connect … lookup=trusted result=receiving_only`가 같은 키로 찍히면 클릭 없이 연결된 것입니다.
- `helper retry attempt=<n> delay_ms=<ms> reason=<상태>`, `helper wait reason=<상태|terminal:상태>`: 도우미의 다음 행동.

## 합성 데이터로 확인

`TTS_REQUIRE_STABLE_SIGNING=1 ./build.sh build`는 앱과 도우미의 안정적인 서명과 강화 런타임을 확인합니다. `./build.sh test`는 저장 충돌과 소켓 재시작을 포함한 단위 테스트를 실행합니다.

`python3 Tests/Fixtures/run_agent_app_connections.py`는 직접 실행하는 서명된 테스트 호스트 두 개, 동일한 서명 도우미의 stdio MCP, 실제 수신 제어기와 SQLite 저장소를 사용합니다. 합성 대본과 시험 전용 키 저장소를 사용합니다. 실제 에이전트 앱의 호스트 등록, 운영 키체인과 앱 UI는 별도 검증이 필요합니다. 이전 단일 연결 후보용 수동 하네스는 새 승인 흐름의 통과 기준에 포함하지 않습니다.

`python3 Tests/Fixtures/run_local_draft_candidate.py --preview`는 합성 제품·프리뷰 리스너를 동시에 띄워 소켓과 서명 ID가 분리되는지 확인합니다. `python3 Tests/Fixtures/run_tts_preview_isolation.py`는 임시 프로필에서 설정, 키 파일, SQLite, 지시 저장소와 계정 연결 차단을 확인합니다.
