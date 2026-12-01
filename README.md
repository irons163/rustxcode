# RustXcode

以 Swift / SwiftUI 寫成的 macOS Rust IDE，介面、配色與操作方式盡量比照 Xcode。

- 視窗結構：Navigator（左）、Editor（中，含分頁列與 Jump Bar）、Inspector（右）、Debug Area（下），Toolbar 有 ▶ / ■、Scheme › Destination 選擇器與 Activity View。
- 編輯器配色採用 Xcode「Default (Light)」與「Default (Dark)」主題色值，字型為 SF Mono。

## 建置與執行

需求：Apple Silicon Mac（不支援 Intel）、macOS 15 以上、Xcode 26（Swift 6）、Rust 工具鏈（`rustup`、`cargo`）。

```bash
./Scripts/build-app.sh          # 產生 build/RustXcode.app（release，Apple Silicon）
open build/RustXcode.app
```

也可直接帶入專案路徑：

```bash
build/RustXcode.app/Contents/MacOS/RustXcode /path/to/crate
```

開發用：`swift build`、`swift test`。

整合測試會實際呼叫 rust-analyzer、cargo、llvm-cov，預設略過，以 `RX_INTEGRATION=1` 開啟：

```bash
RX_INTEGRATION=1 swift test
```

### 發佈（簽章與公證）

`build-app.sh` 支援 Developer ID 簽章（Hardened Runtime）、`notarytool` 公證與 staple，以及 DMG：

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE=my-profile DMG=1 ./Scripts/build-app.sh
```

版本號以 `VERSION`、`BUILD_NUMBER` 指定。DMG 內含「應用程式」捷徑，可直接拖曳安裝。設定公證時，會先公證 App 並附上票據，再製作及公證 DMG。

`NOTARY_PROFILE` 需搭配 `SIGN_IDENTITY`，並先以 `xcrun notarytool store-credentials my-profile` 建立。未設定 `SIGN_IDENTITY` 時使用 ad-hoc 簽章，只適合在本機測試，不能用來對外發佈。

### 選用元件

- **rust-analyzer**：程式碼補全、Quick Help、Jump to Definition、即時錯誤、語意上色。若未安裝，編輯器上方會出現提示列，按「Install」會執行 `rustup component add rust-analyzer`。
- **lldb-dap**（隨 Xcode 安裝）：中斷點除錯。第一次除錯時 macOS 會跳出「Developer Tools Access」授權視窗；也可以執行一次 `sudo DevToolsSecurity -enable` 永久允許。
- **llvm-tools**：Code Coverage。若未安裝，第一次收集覆蓋率時會執行 `rustup component add llvm-tools`。

## 功能

| 區域 | 內容 |
| --- | --- |
| Welcome 視窗 | Create New Project…、Clone Git Repository…、Open Existing Project…、最近專案 |
| New Project | 範本選擇（Command Line Tool、Library、Procedural Macro、WebAssembly Library、Cargo Workspace）→ 選項 → 存放位置，背後執行 `cargo new` |
| Project navigator ⌘1 | 檔案樹、Git 狀態標記（M/A/?/D）、單擊開啟斜體預覽分頁、雙擊固定分頁、右鍵新增/重新命名/刪除、底部篩選 |
| Source Control ⌘2 | Changes / Repositories（分支、遠端、Tag、最近提交），Commit 視窗（⌥⌘C）；Commit、Pull、切換分支前會先存檔，Discard Changes 需要確認，Git 失敗時會顯示錯誤訊息 |
| Symbols ⌘3 | 依型別、函式、常數、巨集分組，impl 方法併入所屬型別 |
| Find ⌘4 | 專案搜尋 / 取代，Text / References / Regular Expression，Containing / Matching Word / Starting With / Ending With |
| Issues ⌘5 | Buildtime / Live，依檔案分組，Fix-it 套用、`rustc --explain` 連結 |
| Tests ⌘6 | 自動找出 `#[test]`，菱形狀態圖示，可執行單一測試、檔案或全部 |
| Debug ⌘7 | CPU / Memory / Disk 即時儀表（含走勢圖），執行緒與呼叫堆疊，點選 frame 跳到原始碼 |
| Breakpoints ⌘8 | 依檔案列出、啟用/停用、刪除，每列可開啟中斷點編輯器 |
| Reports ⌘9 | Build / Run / Test / Coverage / Archive / Clean / Analyze 紀錄，保留 ANSI 顏色的完整日誌；Coverage 報表列出各檔案覆蓋率 |
| 中斷點 | 與 Xcode 相同：Gutter 點擊新增、再點一下停用/啟用、雙擊或右鍵「Edit Breakpoint…」開啟編輯器、拖出 Gutter 刪除。編輯器支援 Condition、Ignore 次數、Action（Log Message 可用 `{expr}` / `@expr@` 內插、Debugger Command）、「Automatically continue after evaluating actions」（Logpoint） |
| Editor | 語法上色（詞法 + rust-analyzer 語意）、行號 Gutter、目前行醒目、行尾錯誤橫幅、`<#placeholder#>` 佔位符（Tab 切換）、自動縮排與括號配對、Minimap、Jump Bar（⌃6 文件項目）、⌘-click 跳到定義、⌥-click Quick Help |
| 檔案安全 | 存檔前比對磁碟內容，檔案被其他程式修改或刪除時會先詢問（覆寫／放棄修改／取消）；關閉分頁、視窗或結束 App 時若無法存檔，可取消關閉；非 UTF-8 與二進位檔案不會被開啟編輯或覆寫；保留 CRLF 與檔案權限；重新命名或移動資料夾時同步更新已開啟的檔案與中斷點 |
| 多重游標 | ⌃⇧-click 加游標、⌥-拖曳欄選取、⌥⌘E / ⌥⇧⌘E 選取下一個/上一個相同文字、⌃⇧↑ / ⌃⇧↓ 在上/下行加游標；每次輸入或刪除會同時套用到所有游標，並合併為一個 Undo 步驟；複製/剪下會包含所有選取範圍，貼上時若行數與游標數相同則逐行分配 |
| Edit All in Scope ⌃⌘E | 以 rust-analyzer 的 documentHighlight 找出同一符號，原地同步編輯（無 LSP 時退回同一區塊內的文字比對），Esc 或點擊其他位置結束 |
| Find Bar | Xcode 風格的編輯器內搜尋列（⌘F / ⌥⌘F 取代）：Containing / Matching Word / Starting With / Ending With、Regular Expression、Ignore Case、符合數、Replace / Replace All（單一 Undo）、⌘G / ⇧⌘G、⌘E 以選取文字搜尋 |
| 分割編輯器 | 與 Xcode 相同的多個 Editor：右側（⌃⌘T）或下方（⌃⌥⌘T）新增，每個 Editor 有自己的分頁列與 Jump Bar，可拖曳調整大小；同一檔案在多個 Editor 共用內容與 Undo，但各自保有游標、捲動位置與摺疊狀態 |
| 程式碼摺疊 | Gutter 右側的摺疊 Ribbon（滑過時標示區塊範圍、點擊摺疊/展開），摺疊後以「⋯」膠囊顯示（點擊展開），可摺疊 `{ … }` 區塊與 `/* … */` 註解；游標不會停在摺疊內容中，跳到摺疊內的位置會自動展開 |
| Authors ⌃⇧⌘A | 編輯器左側顯示 `git blame`（作者、相對時間，同一提交合併顯示），點擊顯示提交詳情與「Show Code Review」 |
| Code Review ⌥⇧⌘↩ | 與 HEAD 並排比較，刪除/新增行以紅綠底色標示，左側為 HEAD 唯讀版本、右側可直接編輯（與主編輯器共用內容與 Undo），差異標示會隨編輯更新 |
| Code Coverage | Scheme › Test 勾選「Code Coverage」後，⌘U 以 `-C instrument-coverage` 執行測試，`llvm-cov` 匯出結果；Gutter 右側顯示每行執行次數，未執行的行以底色標示（Editor › Code Coverage 切換） |
| Completion | Xcode 風格補全清單（左側型別、彩色標記、匹配字元加粗、底部說明），函式參數以佔位符插入 |
| Inspector | File（名稱、路徑、縮排設定）、History（git log）、Quick Help |
| Debug Area | 除錯工具列（Continue/Step Over/Into/Out）、Variables 與 Watch 運算式（「+」新增，每次停止時重新求值、依專案保存）、Console（程式在 PTY 中執行，除錯時同樣可輸入 stdin；停止時可輸入 LLDB 指令、ANSI 顏色） |
| Project 編輯器 | 點選專案根目錄：Identity、Targets、Dependencies（`cargo add` / `cargo remove`）、Features、Build Settings |
| Scheme 編輯器 ⌘< | Build（features）、Run（組態、參數、環境變數、工作目錄、是否除錯）、Test、Analyze（clippy） |
| Library ⇧⌘L | Rust 程式碼片段，插入後可用 Tab 填佔位符 |
| Destination | Toolbar 可選「My Mac」或任一已安裝的 Rust target（`rustup target list --installed`），非本機 target 以 `cargo run --target` 執行 |
| Archive / Organizer ⌥⇧⌘O | Product › Archive 以 release 建置並封裝成 `.rxarchive`（執行檔 + Info.plist，存於 `~/Library/Developer/RustXcode/Archives`）；Organizer 依日期列出，可 Show in Finder、Export（zip 或執行檔）、Delete |
| Settings ⌘, | General、Themes（內建 Default / High Contrast / Midnight / Dusk / Sunset，可複製後逐項調色並分別指定淺色/深色模式主題）、Text Editing、Key Bindings（搜尋指令、錄製新快速鍵、衝突提示、還原預設）、Locations |

## 鍵盤快速鍵（與 Xcode 相同）

以下為預設值，可在 Settings › Key Bindings 修改。

| 動作 | 快速鍵 |
| --- | --- |
| Build / Run / Test / Analyze（clippy） | ⌘B / ⌘R / ⌘U / ⇧⌘B |
| Stop / Clean Build Folder | ⌘. / ⇧⌘K |
| Run Without Building | ⌃⌘R |
| Edit Scheme | ⌘< |
| Open Quickly | ⇧⌘O |
| 顯示/隱藏 Navigator、Inspector、Debug Area | ⌘0 / ⌥⌘0 / ⇧⌘Y |
| 切換 Navigator / Inspector | ⌘1…⌘9 / ⌥⌘1…⌥⌘3 |
| Activate Console | ⇧⌘C |
| Find / Find and Replace（編輯器）| ⌘F / ⌥⌘F |
| Find Next / Previous / Use Selection for Find | ⌘G / ⇧⌘G / ⌘E |
| Find in Project / Find and Replace in Project | ⇧⌘F / ⌥⇧⌘F |
| Jump to Line / Document Items | ⌘L / ⌃6 |
| Jump to Definition / Go Back / Go Forward | ⌃⌘J（或 ⌘-click）/ ⌃⌘← / ⌃⌘→ |
| Next / Previous Issue | ⌘' / ⌘" |
| Reveal in Project Navigator | ⇧⌘J |
| Comment Selection / Shift Left / Shift Right | ⌘/ / ⌘[ / ⌘] |
| Move Line Up / Down | ⌥⌘[ / ⌥⌘] |
| Re-Indent / Format File | ⌃I / ⌃⇧I |
| Edit All in Scope | ⌃⌘E |
| Select Next / Previous Occurrence | ⌥⌘E / ⌥⇧⌘E |
| Add Cursor Above / Below | ⌃⇧↑ / ⌃⇧↓ |
| Rename（Refactor） | Editor › Refactor › Rename… |
| Authors / Show Code Review | ⌃⇧⌘A / ⌥⇧⌘↩ |
| Organizer | ⌥⇧⌘O |
| Show Completions | Esc 或 ⌃Space |
| Minimap | ⌃⇧⌘M |
| 新增 Editor（右側 / 下方）/ 關閉 Editor | ⌃⌘T / ⌃⌥⌘T / ⌃⇧⌘W |
| 切換到下一個 Editor | ⌥⌘` |
| Fold / Unfold | ⌥⌘← / ⌥⌘→ |
| Fold Methods & Functions / Fold Comment Blocks / Unfold All | ⌥⇧⌘← / ⌃⇧⌘← / ⌥⇧⌘→ |
| Add Breakpoint / Activate Breakpoints | ⌘\ / ⌘Y |
| Continue / Step Over / Step Into / Step Out | ⌃⌘Y / F6 / F7 / F8 |
| Commit | ⌥⌘C |
| Close Tab / Close Window | ⌘W / ⇧⌘W |
| Clear Console | ⌘K |

## 架構

```
Sources/RustXcode/
  App/        App 進入點、選單（Commands）、偏好設定、Key Bindings 與指令表、AppDelegate
  Editor/     NSTextView（TextKit 1）編輯器、Lexer、增量上色、Gutter、Minimap、摺疊、多重游標、Find Bar、主題、Blame、補全視窗、Outline 解析
  Workspace/  Workspace 模型、文件、檔案樹（FSEvents）、Issues、Git、Find、Console
  Build/      cargo build/run/test/clean/clippy、測試結果解析、Coverage（LCOV）、Archive
  LSP/        JSON-RPC 傳輸、LSP client、rust-analyzer 服務
  Debugger/   lldb-dap（Debug Adapter Protocol）、行程 CPU / 記憶體監看
  Views/      SwiftUI 介面：Navigators、Editor 區域、比較檢視、Inspector、Debug Area、Organizer、Sheets、Welcome、Settings
```

- 版面以 SwiftUI `NavigationSplitView` + `.inspector` 組成；程式碼編輯器、Gutter、Console 以 AppKit 實作並用 `NSViewRepresentable` 包裝。
- 分割編輯器：每個檔案只有一個 `NSTextStorage`，每個 Editor 各自掛上一組 `NSLayoutManager` / `NSTextView`（TextKit 1 原生支援），所以編輯、上色與 Undo 自動同步。
- 程式碼摺疊在 `CodeLayoutManager` 中實作：被摺疊的字元產生 null glyph、換行改成零寬度控制字元，第一個字元畫成「⋯」膠囊；摺疊範圍會隨編輯位移。
- 多重游標：主游標用 NSTextView 原生選取，其他游標存在 `extraSelections`，每次輸入時由後往前套用到所有位置並包成一個 Undo 群組。
- 主題：所有編輯器顏色都是動態 `NSColor`，讀取目前主題的快照，所以切換主題或淺/深色模式時立即重繪，不需重建文字。
- 快速鍵：選單項目從 `KeyBindings` 讀取 `KeyboardShortcut`，修改後選單即時更新。
- 建置訊息使用 `cargo --message-format=json-diagnostic-rendered-ansi` 解析成 Issue；rustc 的 suggestion 轉成 Fix-it。
- 除錯透過 Xcode 內建的 `lldb-dap`，並載入 Rust 的 LLDB formatter（`lldb_lookup.py`）；程式以 DAP `runInTerminal` 在 RustXcode 的 PTY 中啟動，因此除錯時 Console 也能輸入 stdin。條件、忽略次數與 Logpoint 直接對應 DAP 的 `condition` / `hitCondition` / `logMessage`。
- CPU / 記憶體儀表以 `proc_pidinfo` / `proc_pid_rusage` 每秒取樣。
- 專案狀態（分頁、版面、Scheme、中斷點、Watch）存在使用者預設值中，不會在專案資料夾留下檔案。
