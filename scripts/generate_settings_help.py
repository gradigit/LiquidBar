#!/usr/bin/env python3
"""Generates SettingsHelp.swift's tip table and the en/ko SettingsHelp.strings
from one list, so code and translations never drift apart."""
import pathlib, sys

ROOT = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent

# (setting label or title as passed to L10n.tr, English help, Korean help)
TIPS = [
    # General · Taskbar and Layout
    ("Taskbar Height:", "Height of the bar in points. Window items, icons and readings scale with it.",
     "작업 표시줄의 높이(포인트)입니다. 윈도우 항목, 아이콘, 표시기가 함께 커지거나 작아집니다."),
    ("Enlarge bar on dense external displays (e.g. 4K)",
     "On dense external displays, such as a 32-inch 4K at native resolution, grow the bar to about the same physical size as on a 27-inch QHD.",
     "32인치 4K를 기본 해상도로 쓰는 것처럼 픽셀 밀도가 높은 외장 디스플레이에서 작업 표시줄을 27인치 QHD와 비슷한 실제 크기로 키웁니다."),
    ("Position:", "The screen edge the bar sits on. Left and right make it a vertical bar.",
     "작업 표시줄이 놓일 화면 가장자리입니다. 왼쪽이나 오른쪽을 고르면 세로 막대가 됩니다."),
    ("Item Sizing:", "Uniform gives every window item the same width. Auto fits each item to its title, up to the maximum width.",
     "균일은 모든 윈도우 항목을 같은 너비로 맞춥니다. 자동은 각 항목을 제목에 맞추되 최대 너비를 넘지 않습니다."),
    ("Max Item Width:", "The widest a single window item can get, so a few windows never stretch across the whole bar.",
     "윈도우 항목 하나가 넓어질 수 있는 최대 너비입니다. 윈도우가 몇 개뿐이어도 작업 표시줄 전체로 늘어나지 않습니다."),
    ("Max Title Width:", "With Auto sizing, how long a window title can run before it ends in an ellipsis.",
     "자동 크기에서 윈도우 제목이 말줄임표로 줄어들기 전까지 표시되는 최대 길이입니다."),
    ("Center icons-only bottom bar", "When titles are hidden, center the icons in a bottom bar like the Dock.",
     "제목을 숨겼을 때 하단 작업 표시줄의 아이콘을 Dock처럼 가운데에 모읍니다."),
    # General · Displays and full screen
    ("Bar Displays:", "Show a bar on every display, or only on the main display.",
     "모든 디스플레이에 작업 표시줄을 표시할지, 주 디스플레이에만 표시할지 고릅니다."),
    ("Window Scope:", "Per Display lists only the windows on each bar's own display. All Windows Everywhere lists every window on every bar.",
     "디스플레이별은 각 작업 표시줄에 그 디스플레이의 윈도우만 보여 줍니다. 모든 디스플레이의 윈도우는 모든 작업 표시줄에 모든 윈도우를 보여 줍니다."),
    ("Full Screen", "What the bar does when an app goes full screen: hide, appear when you move the pointer to the edge, or hide only for full-screen video.",
     "앱이 전체 화면이 될 때 작업 표시줄의 동작입니다. 숨기거나, 포인터를 가장자리로 옮기면 나타나게 하거나, 전체 화면 동영상에서만 숨길 수 있습니다."),
    # General · Sidebar
    ("Enable sidebar mode", "Turn a left or right bar into a sidebar that can collapse to icons or hide until you reach the edge.",
     "왼쪽이나 오른쪽 작업 표시줄을 아이콘만 남기거나 가장자리에 닿을 때까지 숨길 수 있는 사이드바로 바꿉니다."),
    ("Sidebar Default:", "How the sidebar starts: fully expanded, as a column of icons, or hidden with a thin edge to peek from.",
     "사이드바의 시작 상태입니다. 완전히 펼치거나, 아이콘 열로 줄이거나, 가는 가장자리만 남기고 숨길 수 있습니다."),
    ("Sidebar Trigger:", "What opens a collapsed sidebar: a click, hovering at the edge, or either.",
     "접힌 사이드바를 여는 방법입니다. 클릭, 가장자리에 포인터 올리기, 또는 둘 다를 고를 수 있습니다."),
    ("Enable sidebar tile zone", "Reserve part of the sidebar for plugin tiles. Needs sidebar mode and plugins.",
     "사이드바 일부를 플러그인 타일용으로 비워 둡니다. 사이드바 모드와 플러그인이 필요합니다."),
    ("Tile popups: one at a time", "Opening a tile's popup closes any other open tile popup.",
     "타일 팝업을 열면 열려 있던 다른 타일 팝업이 닫힙니다."),
    ("Overlay Hover Delay:", "How long app-group and tile overlays stay open after the pointer leaves, in milliseconds.",
     "포인터가 벗어난 뒤 앱 그룹과 타일 오버레이가 열려 있는 시간(밀리초)입니다."),
    ("Enable hover intent guard", "Keep an overlay open while the pointer travels from the bar to it, so a diagonal move does not close it.",
     "포인터가 작업 표시줄에서 오버레이로 이동하는 동안 오버레이를 열어 두어, 대각선으로 움직여도 닫히지 않게 합니다."),
    # General · Switcher
    ("Enable keyboard switcher overlay", "Replace Cmd-Tab with LiquidBar's switcher, which lists every window instead of every app. Needs Input Monitoring.",
     "Cmd-Tab을 앱이 아니라 모든 윈도우를 보여 주는 LiquidBar 전환기로 바꿉니다. 입력 모니터링 권한이 필요합니다."),
    ("Show window thumbnails in the switcher", "Show a picture of each window in the switcher. Needs Screen Recording.",
     "전환기에 각 윈도우의 미리보기 이미지를 표시합니다. 화면 기록 권한이 필요합니다."),
    ("Switcher Layout:", "Show a grid, a horizontal carousel that enlarges the selected preview, or a compact row.",
     "그리드, 선택한 미리보기를 확대하는 가로 캐러셀, 작은 카드 한 줄 중에서 선택합니다."),
    ("Switcher Hotkey:", "The shortcut that opens the switcher. Keep holding the modifier and press the key again to move through windows.",
     "전환기를 여는 단축키입니다. 보조 키를 누른 채 키를 다시 누르면 다음 윈도우로 이동합니다."),
    ("Switcher Windows:", "List windows from every display, or only from the display you are working on.",
     "모든 디스플레이의 윈도우를 보여 줄지, 지금 작업 중인 디스플레이의 윈도우만 보여 줄지 고릅니다."),
    ("Scroll Wheel:", "What scrolling over the bar does: step through windows, hide or show the bar, change the volume, or nothing.",
     "작업 표시줄 위에서 스크롤할 때의 동작입니다. 윈도우를 차례로 전환하거나, 작업 표시줄을 숨기거나 보이거나, 음량을 조절하거나, 아무것도 하지 않을 수 있습니다."),
    ("Show launcher button", "Add a button to the bar that opens your launcher.",
     "런처를 여는 버튼을 작업 표시줄에 추가합니다."),
    ("Launcher Action:", "What the launcher button opens: Spotlight, Raycast, Alfred or a URL you choose.",
     "런처 버튼이 여는 대상입니다. Spotlight, Raycast, Alfred 또는 직접 지정한 URL을 고를 수 있습니다."),
    ("Custom URL:", "The URL the launcher button opens, for example a raycast:// or alfred:// link.",
     "런처 버튼이 여는 URL입니다. 예를 들어 raycast:// 또는 alfred:// 링크를 쓸 수 있습니다."),
    # General · Window behavior
    ("Icons only (hide window titles)", "Show only app icons, without window titles, like the Dock.",
     "Dock처럼 윈도우 제목 없이 앱 아이콘만 표시합니다."),
    ("Group windows by app", "Combine each app's windows into one item. Hover it to see and pick a window.",
     "앱마다 윈도우를 항목 하나로 묶습니다. 항목에 포인터를 올리면 윈도우를 보고 고를 수 있습니다."),
    ("Tabbed taskbar (focused item expanded)", "Show the front window with its title and the rest as icons, so the bar stays short.",
     "맨 앞 윈도우는 제목과 함께, 나머지는 아이콘으로만 보여 주어 작업 표시줄을 짧게 유지합니다."),
    ("Show hidden apps (dimmed)", "Keep windows of hidden apps (Cmd-H) on the bar, dimmed, so one click brings them back.",
     "가린 앱(Cmd-H)의 윈도우를 흐리게 작업 표시줄에 남겨 두어 클릭 한 번으로 다시 불러올 수 있게 합니다."),
    ("Hidden Mode:", "Where hidden apps' windows appear: in their usual place, dimmed, or moved to the right end of the bar.",
     "가린 앱의 윈도우를 표시할 위치입니다. 원래 자리에 흐리게 두거나 작업 표시줄 오른쪽 끝으로 모을 수 있습니다."),
    ("Show minimized windows (dimmed)", "Keep minimized windows on the bar, dimmed, as Windows does.",
     "Windows처럼 최소화한 윈도우를 흐리게 작업 표시줄에 남겨 둡니다."),
    ("Minimized Mode:", "Where minimized windows appear: in their usual place, dimmed, or moved to the right end of the bar.",
     "최소화한 윈도우를 표시할 위치입니다. 원래 자리에 흐리게 두거나 작업 표시줄 오른쪽 끝으로 모을 수 있습니다."),
    ("Adjust windows for taskbar (Accessibility)", "Move and resize windows so they never sit under the bar. Needs Accessibility.",
     "윈도우가 작업 표시줄에 가려지지 않도록 위치와 크기를 조정합니다. 손쉬운 사용 권한이 필요합니다."),
    ("Second Click:", "What clicking the item of the window already in front does: hide the app, minimize the window, or nothing.",
     "이미 맨 앞에 있는 윈도우의 항목을 다시 클릭할 때의 동작입니다. 앱을 가리거나, 윈도우를 최소화하거나, 아무것도 하지 않을 수 있습니다."),
    ("Middle Click:", "What middle-clicking a window's item does: close the window, or open another window of the app, as on Windows. An app without a New Window command just comes to the front. Shift-click always opens a new window.",
     "윈도우 항목을 가운데 버튼으로 클릭할 때의 동작입니다. 윈도우를 닫거나, Windows처럼 그 앱의 새로운 윈도우를 엽니다. 새로운 윈도우 명령이 없는 앱은 앞으로 나오기만 합니다. Shift를 누른 채 클릭하면 항상 새로운 윈도우가 열립니다."),
    # General · System
    ("Language:", "The language of LiquidBar's menus and settings. System follows your Mac.",
     "LiquidBar 메뉴와 설정의 언어입니다. 시스템을 고르면 Mac의 언어를 따릅니다."),
    ("Auto-hide macOS Dock", "Turn on the Dock's own auto-hide, so the Dock and LiquidBar don't compete for the screen edge. This changes the macOS Dock setting.",
     "Dock과 LiquidBar가 화면 가장자리를 두고 겹치지 않도록 Dock 자동 가리기를 켭니다. macOS의 Dock 설정이 바뀝니다."),
    ("Show menu bar icon", "Show LiquidBar's icon in the menu bar, for quick access to settings, zones and Quit. Without it, right-click empty space on the bar.",
     "메뉴 막대에 LiquidBar 아이콘을 표시해 설정, 영역, 종료에 빠르게 접근할 수 있게 합니다. 아이콘이 없을 때는 작업 표시줄의 빈 공간을 오른쪽 클릭하세요."),
    ("Launch at login", "Start LiquidBar automatically when you log in.",
     "로그인할 때 LiquidBar를 자동으로 실행합니다."),
    # Appearance · Surface
    ("Theme:", "Light or dark, or follow the macOS appearance.",
     "라이트나 다크를 고르거나 macOS의 화면 모드를 따릅니다."),
    ("Bar Style:", "Flush runs edge to edge with square corners. Floating is a rounded bar that floats above the screen edge.",
     "가장자리 맞춤은 모서리 없이 화면 끝에서 끝까지 이어집니다. 플로팅은 화면 가장자리 위에 떠 있는 둥근 작업 표시줄입니다."),
    ("Glass Style:", "Regular is frosted. Clear lets more of the desktop show through.",
     "일반은 반투명한 유리입니다. 투명은 데스크탑이 더 많이 비쳐 보입니다."),
    ("Icon Size:", "Size of app icons on the bar, in points.",
     "작업 표시줄에 표시되는 앱 아이콘의 크기(포인트)입니다."),
    ("Title Font Size:", "Size of window titles on the bar, in points.",
     "작업 표시줄에 표시되는 윈도우 제목의 글자 크기(포인트)입니다."),
    # Appearance · Motion & depth
    ("Hover Highlight:", "How strongly an item lights up under the pointer.",
     "포인터가 올라간 항목이 강조되는 정도입니다."),
    ("Visual Depth:", "How much shadow, light and layering hover, focus, badges and stacks get.",
     "포인터 강조, 포커스, 배지, 스택에 적용되는 그림자와 빛, 겹침의 정도입니다."),
    ("Animation Profile:", "The feel of every animation: a balanced spring, quick and minimal, or rich and expressive.",
     "모든 애니메이션의 느낌입니다. 균형 잡힌 스프링, 빠르고 간결한 동작, 풍부하고 표현적인 동작 중에서 고릅니다."),
    # Appearance · Focus & groups
    ("Focused Indicator:", "How the window in front is marked: a highlighted tile or a small dot.",
     "맨 앞 윈도우를 표시하는 방법입니다. 강조된 타일이나 작은 점을 고를 수 있습니다."),
    ("Group Stacks:", "How grouped windows are drawn behind an app's icon: filled glass panes or outlines.",
     "앱 아이콘 뒤에 묶인 윈도우를 그리는 방법입니다. 채워진 유리판이나 윤곽선을 고를 수 있습니다."),
    ("Stack Geometry:", "How far the stacked panes fan out behind a grouped item.",
     "묶인 항목 뒤로 겹쳐진 판이 펼쳐지는 정도입니다."),
    ("Spread stacks on hover", "Fan a group's panes apart when the pointer is over it.",
     "포인터를 올리면 그룹의 판을 부채꼴로 펼칩니다."),
    ("Show group count badge", "Show how many windows an app group holds.",
     "앱 그룹에 윈도우가 몇 개 있는지 표시합니다."),
    ("Badge Style:", "How the window count looks: a plain number, a pill or a separator.",
     "윈도우 개수 배지의 모양입니다. 숫자만, 알약 모양, 구분선 중에서 고릅니다."),
    # Appearance · System indicators
    ("Show system indicators", "Show CPU, GPU, memory, temperature and AI usage readings on the bar. Hover one for details; click CPU, GPU or RAM to open LiquidScope.",
     "CPU, GPU, 메모리, 온도, AI 사용량을 작업 표시줄에 표시합니다. 포인터를 올리면 자세한 정보가 나타나고, CPU, GPU, RAM을 클릭하면 LiquidScope가 열립니다."),
    ("Placement:", "Where the readings sit: among window items (drag to reorder), before or after them, or pinned to the bar's left or right end.",
     "표시기의 위치입니다. 윈도우 항목 사이(드래그로 순서 변경), 항목 앞이나 뒤, 또는 작업 표시줄 왼쪽이나 오른쪽 끝에 고정할 수 있습니다."),
    ("Display:", "Show the readings on every display's bar or on one display only.",
     "모든 디스플레이의 작업 표시줄에 표시기를 둘지, 한 디스플레이에만 둘지 고릅니다."),
    ("Chip Size:", "How much room each reading takes. Compact fits a label and value; Dense and Micro squeeze more readings onto a short bar.",
     "표시기 하나가 차지하는 크기입니다. 컴팩트는 이름과 값을 함께 담고, 촘촘하게와 아주 작게는 짧은 작업 표시줄에 더 많은 표시기를 넣습니다."),
    ("Appearance:", "How each reading is drawn: a glass chip, flat, an underline meter, or plain text.",
     "표시기를 그리는 방식입니다. 유리 칩, 평면, 밑줄 막대, 텍스트만 중에서 고릅니다."),
    ("Temperature:", "The unit for the temperature reading.",
     "온도 표시기의 단위입니다."),
    ("Refresh:", "How often the readings update. Shorter intervals use slightly more energy.",
     "표시기가 갱신되는 주기입니다. 주기가 짧을수록 에너지를 조금 더 씁니다."),
    ("CPU", "Show CPU usage. Click it to open LiquidScope.", "CPU 사용량을 표시합니다. 클릭하면 LiquidScope가 열립니다."),
    ("GPU", "Show GPU usage. Click it to open LiquidScope.", "GPU 사용량을 표시합니다. 클릭하면 LiquidScope가 열립니다."),
    ("RAM", "Show memory use. Click it to open LiquidScope.", "메모리 사용량을 표시합니다. 클릭하면 LiquidScope가 열립니다."),
    ("Temperature", "Show the Mac's thermal state or temperature.", "Mac의 발열 상태나 온도를 표시합니다."),
    ("Claude Bridge:", "Connects LiquidBar to Claude Code's status line so it can read your usage. Your own status line keeps working, and disconnecting restores it exactly.",
     "Claude Code 상태 표시줄에 LiquidBar를 연결해 사용량을 읽습니다. 기존 상태 표시줄은 그대로 작동하며, 연결을 해제하면 원래대로 복원됩니다."),
    ("Graph Samples:", "How many recent readings the graph style keeps.",
     "그래프 표시 방식에서 보관하는 최근 측정값의 개수입니다."),
    # Apps
    ("Blacklisted Apps:", "Apps whose windows never appear on the bar. Hide App from Taskbar in an item's right-click menu adds one. Remove it here to bring it back.",
     "작업 표시줄에 윈도우가 절대 표시되지 않는 앱입니다. 항목의 오른쪽 클릭 메뉴에서 작업 표시줄에서 앱 숨기기를 선택하면 추가됩니다. 다시 표시하려면 여기에서 지우세요."),
    ("Pinned Apps:", "Apps that stay on the bar even when they are not running. Click one to open it or bring it forward. Right-click a pin and choose Options to show its name or to show it on every display. To add one, right-click an item and choose Options > Pin to Taskbar.",
     "실행 중이 아니어도 작업 표시줄에 남아 있는 앱입니다. 클릭하면 열리거나 앞으로 나옵니다. 고정된 앱을 오른쪽 클릭하고 옵션을 선택하면 이름을 표시하거나 모든 디스플레이에 표시할 수 있습니다. 앱을 고정하려면 항목을 오른쪽 클릭하고 옵션 > 작업 표시줄에 고정을 선택하세요."),
    ("Pinned Apps Side:", "The end of the bar that holds pinned apps. On a vertical bar, left is the top and right is the bottom.",
     "고정된 앱이 모이는 작업 표시줄의 끝입니다. 세로 작업 표시줄에서는 왼쪽이 위, 오른쪽이 아래입니다."),
    # Advanced · Permissions
    ("Accessibility:", "Needed to focus, move, resize, hide and close windows, and for zones and window commands.",
     "윈도우를 앞으로 가져오고, 옮기고, 크기를 바꾸고, 가리고, 닫는 데 필요합니다. 영역과 윈도우 명령에도 필요합니다."),
    ("Input Monitoring:", "Needed to catch Cmd-Tab and other global shortcuts before macOS handles them.",
     "macOS보다 먼저 Cmd-Tab 등 전역 단축키를 받는 데 필요합니다."),
    ("Screen Recording:", "Needed for window thumbnails in previews and the switcher. LiquidBar takes still pictures, never a recording.",
     "미리보기와 전환기의 윈도우 썸네일에 필요합니다. LiquidBar는 정지 이미지만 캡처하며 화면을 녹화하지 않습니다."),
    ("Open Settings", "Open this permission in System Settings.", "시스템 설정에서 이 권한을 엽니다."),
    ("Refresh", "Check the permissions again.", "권한 상태를 다시 확인합니다."),
    # Advanced · Previews
    ("Show window previews", "Show a thumbnail of a window when you hover its item. Needs Screen Recording.",
     "항목에 포인터를 올리면 윈도우 썸네일을 표시합니다. 화면 기록 권한이 필요합니다."),
    ("Preview Delay:", "How long to hover over an item before its preview appears, in milliseconds.",
     "미리보기가 나타나기 전까지 항목 위에 포인터를 올려 두어야 하는 시간(밀리초)입니다."),
    ("Preview Memory:", "How much memory thumbnails may use. Low keeps fewer, smaller pictures; High Quality keeps sharper ones.",
     "썸네일이 쓸 수 있는 메모리입니다. 낮음은 더 적고 작은 이미지를, 고화질은 더 선명한 이미지를 보관합니다."),
    # Advanced · Providers
    ("Provider Runtime:", "Lets plugins feed live tiles to the bar. Does nothing unless plugins are enabled under Experimental.",
     "플러그인이 작업 표시줄에 실시간 타일을 제공하게 합니다. 실험적 기능에서 플러그인을 켜지 않으면 아무 효과가 없습니다."),
    ("Enable provider runtime", "Lets plugins feed live tiles to the bar. Does nothing unless plugins are enabled under Experimental.",
     "플러그인이 작업 표시줄에 실시간 타일을 제공하게 합니다. 실험적 기능에서 플러그인을 켜지 않으면 아무 효과가 없습니다."),
    ("Provider Timeout:", "How long LiquidBar waits for a plugin to answer before showing its tile as unavailable, in milliseconds.",
     "플러그인의 응답을 기다리는 시간(밀리초)입니다. 이 시간이 지나면 타일을 사용할 수 없음으로 표시합니다."),
    ("Circuit Breaker:", "After this many failures in a row, LiquidBar stops asking that plugin until plugins reload, so a broken plugin cannot slow the bar.",
     "플러그인이 연속으로 이 횟수만큼 실패하면 플러그인을 다시 불러올 때까지 요청을 멈춥니다. 고장 난 플러그인이 작업 표시줄을 느리게 만들지 않게 합니다."),
    # Advanced · Configuration
    ("Open Config", "Open config.json, which holds every setting, including some not shown here.",
     "모든 설정이 담긴 config.json을 엽니다. 여기에 없는 설정도 포함되어 있습니다."),
    ("Show in Finder", "Show the folder with config.json, workspaces and plugins in Finder.",
     "config.json, 워크스페이스, 플러그인이 있는 폴더를 Finder에서 보여 줍니다."),
    ("Reset All", "Reset every setting to its default.", "모든 설정을 기본값으로 되돌립니다."),
    # Advanced · Diagnostics and experimental
    ("Performance logging", "Write frame rate and timing figures to the system log, for diagnosing lag.",
     "끊김 현상을 진단할 수 있도록 프레임 속도와 시간 측정값을 시스템 로그에 기록합니다."),
    ("Hang diagnostics", "Record extra detail when the bar stalls, for bug reports.",
     "작업 표시줄이 멈출 때 버그 보고에 쓸 자세한 정보를 기록합니다."),
    ("Log Interval:", "How often performance figures are written, in milliseconds.",
     "성능 측정값을 기록하는 주기(밀리초)입니다."),
    ("Enable plugins", "Load plugins from the Plugins folder next to config.json. Plugins can add items and tiles to the bar.",
     "config.json 옆의 Plugins 폴더에서 플러그인을 불러옵니다. 플러그인은 작업 표시줄에 항목과 타일을 추가할 수 있습니다."),
    ("Remember window layouts after display changes", "Experimental: when displays disconnect and come back, put windows back where they were.",
     "실험적 기능: 디스플레이 연결이 끊겼다가 돌아오면 윈도우를 원래 자리로 되돌립니다."),
    ("Enable window tab groups", "Experimental: combine any windows into one bar item with tabs.",
     "실험적 기능: 여러 윈도우를 탭이 있는 작업 표시줄 항목 하나로 묶습니다."),
    ("Group Hover Delay:", "While you drag a window, how long to hover over a tab group before it opens, in milliseconds.",
     "윈도우를 드래그하는 동안 탭 그룹이 열리기까지 그 위에 포인터를 올려 두어야 하는 시간(밀리초)입니다."),
    ("Collapse group on outside click", "Close an open tab group when you click a window item outside it.",
     "그룹 바깥의 윈도우 항목을 클릭하면 열린 탭 그룹을 닫습니다."),
    # Windows
    ("Enable window command hotkeys", "Hotkeys that snap the front window to halves, maximize it or send it to another display, plus Shift-drag zones. Needs Accessibility.",
     "맨 앞 윈도우를 절반으로 배치하거나, 최대화하거나, 다른 디스플레이로 보내는 단축키와 Shift-드래그 영역을 켭니다. 손쉬운 사용 권한이 필요합니다."),
    ("Workspaces & Zones…", "Edit zone layouts, choose one for each display, and save or restore workspaces.",
     "영역 레이아웃을 편집하고, 디스플레이마다 레이아웃을 고르고, 워크스페이스를 저장하거나 복원합니다."),
    ("Show desktop and layout on the bar", "Show a badge at the start of the bar with the desktop's number and its zone layout. Click it to switch layouts.",
     "작업 표시줄 앞쪽에 데스크탑 번호와 영역 레이아웃을 보여 주는 배지를 표시합니다. 배지를 클릭하면 레이아웃을 바꿀 수 있습니다."),
    ("Identify Displays", "Show a large number on each display, so you can tell them apart when numbering them.",
     "각 디스플레이에 큰 번호를 띄워, 번호를 지정할 때 구분할 수 있게 합니다."),
]

# One help text per tab, in tab order. The first line is the title.
TABS = [
    ("General\nHow the bar sits on your screens and what it shows.\n\n"
     "• Taskbar and Layout: the bar's edge, height and item widths.\n"
     "• Displays and Full Screen: which displays get a bar, and what happens in full screen.\n"
     "• Sidebar: a vertical bar that collapses to icons.\n"
     "• Switcher: LiquidBar's window-first Cmd-Tab.\n"
     "• Window Behavior: titles or icons, grouping, hidden and minimized windows, and what clicks do.\n"
     "• System: language, the Dock, the menu bar icon and launching at login.\n\n"
     "Right-click an item for its window and app. Right-click empty space on the bar for LiquidBar itself.",
     "일반\n작업 표시줄이 화면에 놓이는 방식과 표시하는 내용입니다.\n\n"
     "• 작업 표시줄과 레이아웃: 작업 표시줄의 위치, 높이, 항목 너비.\n"
     "• 디스플레이와 전체 화면: 작업 표시줄을 둘 디스플레이와 전체 화면에서의 동작.\n"
     "• 사이드바: 아이콘으로 접히는 세로 막대.\n"
     "• 전환기: 윈도우 중심의 LiquidBar Cmd-Tab.\n"
     "• 윈도우 동작: 제목 또는 아이콘, 앱별 묶기, 가린 윈도우와 최소화한 윈도우, 클릭할 때의 동작.\n"
     "• 시스템: 언어, Dock, 메뉴 막대 아이콘, 로그인 시 실행.\n\n"
     "항목을 오른쪽 클릭하면 그 윈도우와 앱의 메뉴가, 작업 표시줄의 빈 공간을 오른쪽 클릭하면 LiquidBar 메뉴가 열립니다."),
    ("Appearance\nHow the bar looks.\n\n"
     "• Surface: light or dark, flush or floating, regular or clear glass, icon and title sizes.\n"
     "• Motion & Depth: hover strength, shadows and the feel of animations.\n"
     "• Focus & Groups: how the front window and grouped apps are marked.\n"
     "• System Indicators: CPU, GPU, memory, temperature, and Codex and Claude usage on the bar. Hover one for details; click CPU, GPU or RAM to open LiquidScope.",
     "모양\n작업 표시줄의 생김새입니다.\n\n"
     "• 표면: 라이트 또는 다크, 가장자리 맞춤 또는 플로팅, 일반 또는 투명 유리, 아이콘과 제목 크기.\n"
     "• 움직임 및 깊이: 포인터 강조, 그림자, 애니메이션의 느낌.\n"
     "• 포커스 및 그룹: 맨 앞 윈도우와 묶인 앱을 표시하는 방식.\n"
     "• 시스템 표시기: 작업 표시줄의 CPU, GPU, 메모리, 온도, Codex와 Claude 사용량. 포인터를 올리면 자세한 정보가 나타나고, CPU, GPU, RAM을 클릭하면 LiquidScope가 열립니다."),
    ("Apps\nWhich apps the bar shows.\n\n"
     "• Blacklisted apps never appear on the bar.\n"
     "• Pinned apps stay on the bar even when they are closed; click one to open it. Each stays on the display where you pinned it.",
     "앱\n작업 표시줄에 표시할 앱입니다.\n\n"
     "• 제외할 앱은 작업 표시줄에 절대 나타나지 않습니다.\n"
     "• 고정된 앱은 종료된 상태에서도 작업 표시줄에 남아 있으며, 클릭하면 열립니다. 각 앱은 고정한 디스플레이에 표시됩니다."),
    ("Advanced\nPermissions, previews and diagnostics.\n\n"
     "• Permissions: what LiquidBar needs from macOS and why. Click Open Settings to grant one.\n"
     "• Previews: hover thumbnails and how much memory they use.\n"
     "• Providers: settings for plugin tiles. They only matter with plugins enabled under Experimental.\n"
     "• Configuration: every setting lives in config.json, including some not shown here.\n"
     "• Diagnostics and Experimental: logs for bug reports, and features still being tested.",
     "고급\n권한, 미리보기, 진단입니다.\n\n"
     "• 권한: LiquidBar가 macOS에 요청하는 권한과 그 이유. 설정 열기를 클릭해 권한을 허용하세요.\n"
     "• 미리보기: 포인터를 올리면 나타나는 썸네일과 썸네일이 쓰는 메모리.\n"
     "• 제공자: 플러그인 타일 설정. 실험적 기능에서 플러그인을 켰을 때만 의미가 있습니다.\n"
     "• 설정 파일: 모든 설정은 config.json에 있으며, 여기에 없는 설정도 포함되어 있습니다.\n"
     "• 진단과 실험적 기능: 버그 보고용 로그와 아직 시험 중인 기능."),
    ("Windows\nPlacing windows with the keyboard and with zones.\n\n"
     "• Window commands: hotkeys for halves, maximize, a reasonable size and sending a window to another display, with undo.\n"
     "• Zones: hold Shift while dragging a window to snap it into a zone, and add Control to span zones. Edit layouts in Workspaces & Zones.\n"
     "• Displays: number your displays so Send left and Send right go where you expect.",
     "윈도우\n키보드와 영역으로 윈도우를 배치합니다.\n\n"
     "• 윈도우 명령: 절반 배치, 최대화, 적당한 크기, 다른 디스플레이로 보내기 단축키와 실행 취소.\n"
     "• 영역: 윈도우를 드래그하는 동안 Shift를 누르면 영역에 맞춰지고, Control을 더하면 여러 영역에 걸칩니다. 레이아웃은 워크스페이스 및 영역에서 편집합니다.\n"
     "• 디스플레이: 디스플레이에 번호를 지정해 왼쪽으로 보내기와 오른쪽으로 보내기가 원하는 곳으로 가게 합니다."),
    ("About\nLiquidBar's version, updates and project links.",
     "정보\nLiquidBar의 버전, 업데이트, 프로젝트 링크입니다."),
]

EXTRA = [
    ("Help for this tab", "이 탭에 대한 도움말"),
    ("Apply each change as soon as you make it. Turn this off to change several settings and apply them together.",
     "변경 사항을 바로 적용합니다. 끄면 여러 설정을 바꾼 뒤 한꺼번에 적용할 수 있습니다."),
    ("How this reading looks on the bar: a percentage, a bar meter or a graph.",
     "작업 표시줄에서 이 표시기를 보여 주는 방식입니다. 퍼센트, 막대, 그래프 중에서 고릅니다."),
    ("The number this display goes by in Send left, Send right and the zone editor.",
     "왼쪽으로 보내기, 오른쪽으로 보내기, 영역 편집기에서 이 디스플레이를 가리키는 번호입니다."),
    ("Where Send left moves a window from this display. Automatic picks the next display by position.",
     "이 디스플레이에서 왼쪽으로 보내기를 하면 윈도우가 이동할 디스플레이입니다. 자동은 위치상 다음 디스플레이를 고릅니다."),
    ("Where Send right moves a window from this display. Automatic picks the next display by position.",
     "이 디스플레이에서 오른쪽으로 보내기를 하면 윈도우가 이동할 디스플레이입니다. 자동은 위치상 다음 디스플레이를 고릅니다."),
]

def esc(s):
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")

labels = [t[0] for t in TIPS]
assert len(labels) == len(set(labels)), "duplicate label"
pairs = [(en, ko) for _, en, ko in TIPS] + list(TABS) + EXTRA
seen = {}
for en, ko in pairs:
    assert seen.get(en, ko) == ko, f"conflicting translation for {en[:40]}"
    seen[en] = ko

header = "/* Settings help: tooltips and per-tab help. Generated from one list; keep keys in sync. */\n"
(ROOT / "Sources/LiquidBar/Resources/en.lproj/SettingsHelp.strings").write_text(
    header + "".join(f'"{esc(en)}" = "{esc(en)}";\n' for en in seen))
(ROOT / "Sources/LiquidBar/Resources/ko.lproj/SettingsHelp.strings").write_text(
    header + "".join(f'"{esc(en)}" = "{esc(ko)}";\n' for en, ko in seen.items()))

swift_tips = "".join(f'        "{esc(label)}": "{esc(en)}",\n' for label, en, _ in TIPS)
swift_tabs = "".join(f'        "{esc(en)}",\n' for en, _ in TABS)
(ROOT / "Sources/LiquidBar/Settings/SettingsHelpText.swift").write_text(f"""// Generated with the Korean translations in Resources/*/SettingsHelp.strings.
// Keys are the English text; L10n.tr(_:table:) returns the translation.

extension SettingsHelp {{
    /// Setting title or row label (the key passed to L10n.tr) -> its help.
    static let tips: [String: String] = [
{swift_tips}    ]

    /// Help for each settings tab, in tab order. The first line is the title.
    static let tabs: [String] = [
{swift_tabs}    ]
}}
""")
print(f"{len(TIPS)} tips, {len(TABS)} tabs, {len(seen)} strings")
