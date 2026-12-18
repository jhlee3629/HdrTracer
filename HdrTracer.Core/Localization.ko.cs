namespace HdrTracer.Core;

public static partial class Localization
{
    internal static readonly Dictionary<string, string> _ko = new()
    {
        ["menu.settings"]     = "설정",
        ["menu.refresh"]      = "인덱스 새로 고침",
        ["menu.resetCols"]    = "컬럼 너비 초기화",
        ["menu.zoom"]         = "배율",
        ["menu.zoom.in"]      = "확대",
        ["menu.zoom.out"]     = "축소",
        ["menu.zoom.reset"]   = "배율 초기화",
        ["menu.shortcuts"]    = "단축키",
        ["menu.about"]        = "정보",
        ["menu.language"]     = "언어",
        ["menu.lang.ko"]      = "한국어",
        ["menu.lang.en"]      = "영어",
        ["menu.lang.zh"]      = "중국어(간체)",
        ["menu.lang.ja"]      = "일본어",
        ["menu.lang.es"]      = "스페인어",
        ["menu.lang.de"]      = "독일어",
        ["menu.lang.fr"]      = "프랑스어",
        ["menu.searchHelp"]   = "검색 도움말",
        ["menu.export"]       = "결과 내보내기 (CSV)",
        ["ctx.export"]        = "선택 항목 내보내기",
        ["export.done"]       = "{0}개 항목을 CSV로 저장했습니다.",

        ["menu.filter"]  = "필터링",

        ["tip.menu"]     = "메뉴",
        ["tip.minimize"] = "최소화",
        ["tip.maximize"] = "최대화",
        ["tip.restore"] = "복원",
        ["tip.close"]    = "닫기",
        ["tip.search"]   = "검색",
        ["tip.clearSearch"] = "검색어 지우기",
        ["tip.delete"]   = "삭제",
        ["tip.pin"]      = "고정/해제",

        ["search.placeholder"] = "파일 이름 입력 후 Enter",
        ["empty.title"] = "결과가 없습니다",
        ["empty.body"]  = "검색어를 줄이거나 다르게 써보세요\n여러 단어는 모두 포함된 것만 찾습니다\n도움말: 메뉴(HdrTracer ▼) → 검색 도움말",

        ["ctx.open"]       = "열기",
        ["ctx.runAsAdmin"] = "관리자 권한으로 실행",
        ["ctx.openWith"]   = "다른 프로그램으로 열기",
        ["ctx.reveal"]     = "폴더에서 보기",
        ["ctx.searchFolder"] = "이 폴더에서만 검색",
        ["ctx.copyPath"]   = "경로 복사",
        ["ctx.copyName"]   = "이름 복사",
        ["ctx.rename"]     = "이름 바꾸기",
        ["ctx.copyFile"]   = "파일 복사",
        ["ctx.delete"]     = "휴지통으로 삭제",
        ["ctx.properties"] = "속성",
        ["ctx.rename.title"]   = "이름 바꾸기",
        ["ctx.rename.prompt"]  = "새 이름:",
        ["ctx.rename.extWarn"] = "확장자를 바꾸면 파일이 제대로 열리지 않을 수 있습니다.\n그래도 변경하시겠습니까?",
        ["ctx.delete.confirm"] = "이 파일을 휴지통으로 보낼까요?",
        ["ctx.delete.confirm.multi"] = "선택한 {0}개 항목을 휴지통으로 보낼까요?",
        ["ctx.delete.more"] = "…외 {0}개",
        ["ctx.delete.danger"] = "⚠️ 주의: 시스템에 중요한 항목이 포함되어 있습니다. 삭제하면 시스템이 불안정해질 수 있습니다.",
        ["ctx.delete.done.multi"] = "{0}개 항목을 휴지통으로 보냈습니다.",
        ["ctx.delete.partial"] = "{0}개 성공, {1}개 실패",
        ["ctx.copyFile.multi"] = "{0}개 파일이 클립보드에 복사됨",
        ["ctx.copyFile.none"] = "복사할 수 있는 파일이 없습니다",
        ["ctx.copyPath.multi"] = "{0}개 경로 복사됨",
        ["ctx.copyName.multi"] = "{0}개 이름 복사됨",
        ["ctx.open.multi"] = "{0}개 항목 열기",
        ["ctx.open.partial"] = "{0}개 열림, {1}개 실패",
        ["ctx.delete.title"]   = "휴지통으로 삭제",
        ["ctx.error"]          = "오류",
        ["ctx.notExecutable"]  = "실행 가능한 파일이 아닙니다",

        ["filter.doc"]   = "문서",
        ["filter.img"]   = "이미지",
        ["filter.media"] = "미디어",
        ["filter.exe"]   = "실행",
        ["filter.zip"]   = "압축",
        ["filter.size"]       = "크기",
        ["filter.size.10mb"]  = "10MB 이상",
        ["filter.size.100mb"] = "100MB 이상",
        ["filter.size.1gb"]   = "1GB 이상",
        ["filter.date"]       = "기간",
        ["filter.date.today"] = "오늘",
        ["filter.date.week"]  = "최근 1주",
        ["filter.date.month"] = "최근 1달",
        ["filter.date.year"]  = "최근 1년",
        ["filter.clear"]      = "조건 지우기",
        ["filter.kind"]        = "종류",
        ["filter.kind.folder"] = "폴더만",
        ["filter.kind.file"]   = "파일만",

        ["col.drive"] = "DRV",
        ["col.name"]  = "이름",
        ["col.path"]  = "경로",
        ["col.size"]  = "크기",
        ["col.date"]  = "수정 날짜",

        ["status.indexing"] = "드라이브 인덱싱 중...",
        ["status.total"]    = "총",
        ["status.items"]    = "개",
        ["status.results"]  = "개 결과",
        ["status.refreshDone"] = "인덱스 새로 고침 완료",
        ["status.selected"] = "{0}개 선택, {1}",
        ["status.selectedMany"]     = "{0:N0}개 선택",
        ["status.indexingProgress"] = "인덱싱 중… {0}초 경과  ·  {1}",
        ["status.driveDone"]        = "{0} 완료({1:N0})",
        ["status.driveWorking"]     = "{0} 진행 중",

        ["tray.open"] = "HdrTracer 열기",
        ["tray.exit"] = "종료",
        ["tray.pinned"]       = "고정 검색",
        ["tray.pinned.empty"] = "고정된 검색 없음",
        ["tray.settings"]     = "설정",

        ["settings.title"]      = "설정",
        ["settings.indexing"]   = "인덱싱",
        ["settings.usb"]        = "이동식 드라이브 인덱싱",
        ["settings.usb.desc"]   = "USB 드라이브의 파일도 검색에 포함합니다.",
        ["settings.tray"]       = "닫기 버튼을 누르면 트레이로 숨김",
        ["settings.tray.desc"]  = "X 버튼이 종료 대신 트레이로 보냅니다. 진짜 종료는 트레이 우클릭.",
        ["settings.hidden"]      = "숨김·시스템 항목 표시",
        ["settings.hidden.desc"] = "백신 보호 폴더 등 숨김+시스템 속성 항목도 검색 결과에 표시합니다.",
        ["settings.ok"]         = "확인",
        ["settings.usbOn"]      = "확인 누르면 USB 드라이브를 인덱싱합니다.",
        ["settings.usbOff"]     = "확인 누르면 인덱싱된 USB 데이터를 메모리에서 제거합니다.",
        ["settings.usbKeepOn"]  = "변경 없음: USB 드라이브를 계속 인덱싱합니다.",
        ["settings.usbKeepOff"] = "변경 없음: USB 드라이브를 계속 인덱싱하지 않습니다.",
        ["settings.trayOn"]           = "확인 누르면 닫기 버튼이 앱을 트레이로 숨깁니다.",
        ["settings.trayOff"]          = "확인 누르면 닫기 버튼이 앱을 종료합니다.",
        ["settings.trayKeepOn"]       = "변경 없음: 닫기 버튼은 계속 트레이로 숨깁니다.",
        ["settings.trayKeepOff"]      = "변경 없음: 닫기 버튼은 계속 앱을 종료합니다.",
        ["settings.hiddenOn"]         = "확인 누르면 숨김·시스템 항목을 검색 결과에 표시합니다.",
        ["settings.hiddenOff"]        = "확인 누르면 숨김·시스템 항목을 검색 결과에서 숨깁니다.",
        ["settings.hiddenKeepOn"]     = "변경 없음: 숨김·시스템 항목을 계속 표시합니다.",
        ["settings.hiddenKeepOff"]    = "변경 없음: 숨김·시스템 항목을 계속 숨깁니다.",
        ["settings.autostartOn"]      = "확인 누르면 Windows에 로그인할 때 자동으로 실행합니다.",
        ["settings.autostartOff"]     = "확인 누르면 Windows 시작 시 자동 실행을 끕니다.",
        ["settings.autostartKeepOn"]  = "변경 없음: 계속 Windows 시작 시 자동 실행합니다.",
        ["settings.autostartKeepOff"] = "변경 없음: 계속 Windows 시작 시 자동 실행하지 않습니다.",
        ["settings.hotkeyOn"]         = "확인 누르면 Win+Alt+S로 창을 불러올 수 있습니다.",
        ["settings.hotkeyOff"]        = "확인 누르면 Win+Alt+S 단축키를 끕니다.",
        ["settings.hotkeyKeepOn"]     = "변경 없음: Win+Alt+S 단축키를 계속 사용합니다.",
        ["settings.hotkeyKeepOff"]    = "변경 없음: Win+Alt+S 단축키를 계속 쓰지 않습니다.",
        ["settings.restoreOn"]        = "확인 누르면 다음 시작 때 마지막 검색어를 복원합니다.",
        ["settings.restoreOff"]       = "확인 누르면 다음 시작 때 빈 검색창으로 시작합니다.",
        ["settings.restoreKeepOn"]    = "변경 없음: 계속 마지막 검색어를 복원합니다.",
        ["settings.restoreKeepOff"]   = "변경 없음: 계속 빈 검색창으로 시작합니다.",
        ["drag.noAccess"] = "일반 사용자 권한으로 읽을 수 없는 항목 {0}개는 탐색기가 복사할 수 없어 끌어 놓기에서 뺐습니다.",
        ["settings.autostart"]      = "Windows 시작 시 자동 실행",
        ["settings.autostart.desc"] = "로그인하면 트레이에 자동으로 실행됩니다. (작업 스케줄러 등록, UAC 없음)",
        ["settings.autostart.fail"] = "자동 실행 설정 변경에 실패했습니다.",
        ["settings.excluded"]      = "검색에서 제외할 폴더 이름",
        ["settings.excluded.desc"] = "세미콜론(;)으로 구분. 이 이름의 폴더와 그 안의 모든 항목이 결과에서 숨겨집니다. 예: WinSxS; node_modules",
        ["settings.hotkey"]      = "전역 단축키 (Win+Alt+S)",
        ["settings.hotkey.desc"] = "어떤 앱을 쓰는 중에도 Win+Alt+S로 창을 불러옵니다. 창을 치울 때는 Esc를 쓰세요.",
        ["settings.restoreSearch"]      = "시작할 때 마지막 검색어 복원",
        ["settings.restoreSearch.desc"] = "앱을 다시 열면 마지막에 쓴 검색어로 검색된 상태로 시작합니다.",
        ["hotkey.fail"]          = "전역 단축키(Win+Alt+S) 등록 실패 — 다른 프로그램이 이 키를 사용 중일 수 있습니다.",

        ["sc.title"]        = "단축키",
        ["sc.appMenu"]      = "앱 메뉴",
        ["sc.openSettings"] = "설정 열기",
        ["sc.refresh"]      = "인덱스 새로 고침",
        ["sc.zoomIn"]       = "확대",
        ["sc.zoomOut"]      = "축소",
        ["sc.zoomReset"]    = "배율 초기화",
        ["sc.searchBox"]    = "검색창",
        ["sc.pinnedSearch"] = "고정 검색 실행 (📌 위에서부터 1~9)",
        ["sc.focusSearch"]  = "검색창에 포커스",
        ["sc.clearSearch"]  = "검색어 지우기 (비어 있으면 트레이로)",
        ["sc.gotoResults"]  = "결과 리스트로 이동",
        ["sc.resultList"]   = "결과 리스트",
        ["sc.openItem"]     = "선택한 항목 열기",
        ["sc.viewProps"]    = "속성 보기",
        ["sc.copyPath"]     = "전체 경로 복사",
        ["sc.copyName"]     = "파일 이름만 복사",
        ["sc.copyFile"]     = "파일 복사",
        ["sc.upFirst"]      = "↑ (첫 행에서)",
        ["sc.backToSearch"] = "검색창으로 돌아가기",
        ["sc.dblClick"]     = "더블클릭",
        ["sc.globalSc"]     = "전역 단축키",
        ["sc.toggleApp"]    = "어디서든 창을 앞으로 (숨기려면 Esc)",
        ["sc.searchTips"]   = "검색 팁",
        ["sc.tip1"]         = "여러 단어를 공백으로 구분하면 모두 포함하는 결과를 찾습니다 (AND 검색).",
        ["sc.tip2"]         = "한글은 2글자, 영문은 3글자 이상부터 빠른 N-gram 검색이 동작합니다.",
        ["sc.globalHotkey"]      = "창 불러오기 (다른 앱 사용 중에도)",

        ["help.search.title"] = "검색 도움말",
        ["help.search.body"] =
            "#기본 검색\n" +
            "휴가 사진|'휴가'와 '사진'이 모두 이름에 있는 것 (공백 = 그리고)\n" +
            "*.jpg|jpg 파일만  (여러 개 가능: *.jpg *.png)\n" +
            "\n" +
            "#빼고 싶은 게 있을 때\n" +
            "보고서 -임시|이름에 '임시'가 있는 것은 빼고\n" +
            "*.txt -*.log|txt는 찾고 log는 제외\n" +
            "\n" +
            "#특정 폴더 안에서만\n" +
            "사진 D:\\백업\\|D:\\백업 폴더 아래에서만 '사진' 검색\n" +
            "사진 \\여행\\|경로에 '여행' 폴더가 있는 것만\n" +
            "사진 \"D:\\내 문서\\\"|공백이 있는 경로는 따옴표로 묶기\n" +
            "\n" +
            "#이름 모양으로 찾기 (와일드카드)\n" +
            "IMG_*_편집.txt|IMG_로 시작하고 _편집.txt로 끝나는 이름 (확장자까지 포함)\n" +
            "IMG_*_편집*|확장자를 가리지 않고 찾을 때는 끝에 * 를 붙임\n" +
            "보고서*최종.hwp|'보고서'로 시작해 '최종.hwp'로 끝나는 형식\n" +
            "가을_?.jpg|? 는 글자 하나 (가을_1은 되고 가을_12는 안 됨)\n" +
            "프로젝트 folder:|폴더만 찾기 (파일만 찾을 때는 file:)\n" +
            "\n" +
            "#크기·날짜로 거르기\n" +
            "*.mp4 >500MB|500MB보다 큰 mp4만 (단위 필수: KB MB GB TB)\n" +
            ">1GB|1GB 넘는 파일 찾기 (단독 사용 가능)\n" +
            "사진 >2026-01|2026년 1월 이후 수정된 것만 (연-월-일 순서)\n" +
            "*.pdf <2024|2024년 이전에 수정된 pdf\n" +
            "보고서 >week|최근 7일 (today · week · month · year)\n" +
            ">100MB >week|크기와 기간을 함께 쓸 수 있음\n" +
            "\n" +
            "* 이 있으면 이름 전체가 그 모양과 일치해야 합니다.\n" +
            "폴더 검색은 결과를 우클릭해 '이 폴더에서만 검색'을 눌러도 됩니다.\n" +
            "경로만 입력하면 검색되지 않아요. 단어나 확장자와 함께 쓰세요.",

        ["about.title"]   = "정보",
        ["about.version"] = "버전 {0}",
        ["about.desc"]    = "NTFS 파일 시스템을 직접 읽어 빠르게 검색하는 도구입니다.",

        ["refresh.confirm.msg"]   = "인덱스를 처음부터 새로 만듭니다.\n\n잠시 동안 검색이 멈출 수 있습니다. 계속하시겠어요?",
        ["refresh.confirm.title"] = "인덱스 새로 고침",
        ["refresh.fail"]          = "인덱스 새로 고침 실패",

        ["common.error"] = "오류",
        ["common.ok"]     = "확인",
        ["common.cancel"] = "취소",

        ["rd.report.title"]     = "삭제하지 못한 항목",
        ["rd.perm.title"]       = "영구 삭제",
        ["rd.perm.msg"]         = "휴지통으로 보낼 수 없는 항목이 {0}개 있습니다.\n\n영구히 삭제할까요?\n이 작업은 되돌릴 수 없습니다.",
        ["rd.blockedAt"]        = "막힌 항목:",
        ["rd.lock.unknown"]     = "사용 중인 프로그램을 찾지 못했습니다 (시스템이나 백신일 수 있습니다)",
        ["rd.cause.locked"]     = "다른 프로그램이 사용 중",
        ["rd.cause.denied"]     = "권한 없음",
        ["rd.cause.badname"]    = "이름·경로가 비정상",
        ["rd.cause.notempty"]   = "폴더가 비어 있지 않음",
        ["rd.cause.notfound"]   = "이미 없음",
        ["rd.cause.protected"]  = "시스템 보호 경로",
        ["rd.cause.other"]      = "기타 오류",
        ["rd.hint.locked"]      = "위에 표시된 프로그램을 닫고 다시 시도하세요.",
        ["rd.hint.denied"]      = "소유권이 다른 계정(예: TrustedInstaller)에 있을 수 있습니다.",
        ["rd.hint.badname"]     = "탐색기로는 다룰 수 없는 이름입니다. 영구 삭제를 허용하면 지울 수 있습니다.",
        ["rd.hint.notempty"]    = "안의 항목 일부가 지워지지 않았습니다. 위의 다른 원인을 함께 보세요.",
        ["rd.hint.protected"]   = "안전을 위해 영구 삭제로 올리지 않았습니다. 정말 필요하면 탐색기에서 직접 지우세요.",
        ["rd.hint.notfound"]    = "이미 사라진 항목입니다.",
        ["rd.hint.other"]       = "원인을 특정하지 못했습니다.",
        ["dn.permOne"]          = "영구 삭제",
        ["dn.permMulti"]        = "{0}개 항목을 영구 삭제했습니다.",
        ["dn.mixed"]            = "{0}개 삭제 (영구 삭제 {1}개)",
        ["dn.permSuffix"]       = "영구 삭제 {0}개",
        ["dn.cancelled"]       = "삭제를 취소했습니다.",
        ["dn.cancelSuffix"]    = "취소 {0}개",

        ["status.noDrive"] = "드라이브 없음",
        ["status.noNtfs"] = "⚠ 인덱싱 가능한 NTFS 드라이브가 없습니다.",
        ["status.building"] = "인덱스 빌드 중",
        ["err.open"] = "열기 실패: {0}",
        ["err.reveal"] = "폴더에서 보기 실패: {0}",
        ["err.props"] = "속성 보기 실패: {0}",
        ["ctx.copyPath.one"] = "경로 복사됨: {0}",
        ["ctx.copyName.one"] = "이름 복사됨: {0}",
    };
}
