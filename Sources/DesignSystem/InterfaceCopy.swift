import Foundation

/// Shared strings for bilingual call sites. Inline translations take priority.
/// Columns follow the locale order below, independent of the settings menu order.
enum InterfaceCopy {
    static func lookup(_ key: String, language: AppLanguage) -> String? {
        guard let row = rows[key] ?? AppStringCatalog.lookup(key), row.count == 5 else { return nil }
        switch language {
        case .chineseSimplified: return row[0]
        case .japanese: return row[1]
        case .korean: return row[2]
        case .russian: return row[3]
        case .spanish: return row[4]
        case .english, .vietnamese: return nil
        }
    }

    static func render(_ text: String, values: [String]) -> String {
        var result = ""
        var rest = text[...]
        while let start = rest.firstIndex(of: "{") {
            result += rest[..<start]
            rest = rest[rest.index(after: start)...]
            if let end = rest.firstIndex(of: "}"),
               let index = Int(rest[..<end]), values.indices.contains(index) {
                result += values[index]
                rest = rest[rest.index(after: end)...]
            } else {
                result.append("{")
            }
        }
        return result + rest
    }

    private static let rows: [String: [String]] = {
        var result = [String: [String]]()
        for line in table.split(separator: "\n") {
            let values = line.split(separator: "|").map(String.init)
            guard values.count == 6 else { continue }
            result[values[0]] = Array(values.dropFirst())
        }
        return result
    }()

    private static let table = """
Could not save local Git state.|无法保存本地 Git 状态。|ローカルの Git 状態を保存できません。|로컬 Git 상태를 저장할 수 없습니다.|Не удалось сохранить локальное состояние Git.|No se pudo guardar el estado local de Git.
Finish pushing before switching branches or remotes.|请先完成推送再切换分支或远端。|ブランチまたはリモートの変更前にプッシュを完了してください。|브랜치 또는 원격 변경 전에 푸시를 완료하세요.|Завершите отправку перед сменой ветки или сервера.|Completa el envío antes de cambiar de rama o remoto.
Could not verify the GitHub branch.|无法验证 GitHub 分支。|GitHub のブランチを確認できませんでした。|GitHub 브랜치를 확인할 수 없습니다.|Не удалось проверить ветку GitHub.|No se pudo verificar la rama de GitHub.
Git is busy.|Git 正忙。|Git は処理中です。|Git 작업 중입니다.|Git занят.|Git está ocupado.
Actions|操作|操作|작업|Действия|Acciones
Choose a task to prepare a draft|选择任务以起草消息|タスクを選んで下書きを作成|작업을 선택해 초안 작성|Выберите задачу для черновика|Elige una tarea para preparar un borrador
Ask 3012…|问问 3012…|3012 に質問…|3012에 질문…|Спросить 3012…|Pregunta a 3012…
Make a plan…|制定计划…|計画を立てる…|계획 세우기…|Составить план…|Crear un plan…
Message…|发消息…|メッセージ…|메시지…|Сообщение…|Mensaje…
Push not verified. Check the branch on GitHub.|推送未经验证，请在 GitHub 检查分支。|プッシュ未確認。GitHub でブランチを確認してください。|푸시 미확인. GitHub에서 브랜치를 확인하세요.|Отправка не подтверждена. Проверьте ветку на GitHub.|Envío sin verificar. Revisa la rama en GitHub.
Remote changed. Review the branch before pushing.|远端有变动，推送前请检查分支。|リモートに変更があります。プッシュ前にブランチを確認してください。|원격에 변경 사항이 있습니다. 푸시 전에 브랜치를 확인하세요.|На сервере есть изменения. Перед отправкой проверьте ветку.|Hay cambios remotos. Revisa la rama antes de enviar.
Cannot safely push this file|无法安全推送此文件|このファイルは安全にプッシュできません|이 파일을 안전하게 푸시할 수 없습니다|Нельзя безопасно отправить файл|No se puede enviar este archivo de forma segura
No changes to commit.|没有可提交的更改。|コミットする変更はありません。|커밋할 변경 사항이 없습니다.|Нет изменений для коммита.|No hay cambios para confirmar.
Unsaved|未保存|未保存|저장되지 않음|Не сохранено|Sin guardar
Up to date · No new commits|已同步 · 没有新提交|同期済み · 新しいコミットはありません|동기화됨 · 새 커밋 없음|Синхронизировано · Нет новых коммитов|Al día · Sin commits nuevos
Commit selected files before pushing.|请先提交所选文件。|選択したファイルを先にコミットしてください。|선택한 파일을 먼저 커밋하세요.|Сначала создайте коммит выбранных файлов.|Confirma primero los archivos seleccionados.
Import folder|导入文件夹|フォルダを読み込む|폴더 가져오기|Импорт папки|Importar carpeta
Import folder here|将文件夹导入此处|ここにフォルダを読み込む|여기로 폴더 가져오기|Импортировать папку сюда|Importar carpeta aquí
Hold the destination folder → Import folder here|长按目标文件夹 → 将文件夹导入此处|対象を長押し → ここにフォルダを読み込む|대상 폴더 길게 누르기 → 여기로 폴더 가져오기|Удерживайте папку → Импортировать папку сюда|Mantén pulsada la carpeta → Importar carpeta aquí
Cannot read this drop. Choose the folder in Files to grant access. Protected items remain blocked.|无法读取。请在“文件”中选择文件夹以授权。受保护项目仍被阻止。|読み込めません。「ファイル」でフォルダを選択してください。保護された項目は対象外です。|읽을 수 없습니다. 파일에서 폴더를 선택하세요. 보호된 항목은 차단됩니다.|Нет доступа. Выберите папку в «Файлах». Защищённые элементы заблокированы.|No se puede leer. Elige la carpeta en Archivos. Los elementos protegidos siguen bloqueados.
Drop to add to project|松开以添加到项目|ドロップしてプロジェクトに追加|놓아서 프로젝트에 추가|Отпустите для добавления в проект|Suelta para añadir al proyecto
Importing files…|正在导入文件…|ファイルを読み込み中…|파일 가져오는 중…|Импорт файлов…|Importando archivos…
Drop here or choose from Files|拖到此处或从文件选取|ここにドロップするかファイルから選択|여기에 놓거나 파일에서 선택|Перетащите сюда или выберите в Файлах|Suelta aquí o elige en Archivos
Edit in place|直接编辑|直接編集|바로 편집|Править в редакторе|Editar aquí
Match case|区分大小写|大文字と小文字を区別|대소문자 구분|Учитывать регистр|Distinguir mayúsculas
Opening file…|正在打开文件…|ファイルを開いています…|파일 여는 중…|Открытие файла…|Abriendo archivo…
Unsuccessful edits|修改失败|失敗した編集|실패한 수정|Неудачные правки|Cambios fallidos
Inspect project|检查项目|プロジェクトを調査|프로젝트 조사|Изучить проект|Examinar proyecto
Test and review changes|测试并检查改动|変更をテストして確認|변경 사항 테스트 및 검토|Проверить изменения|Probar y revisar cambios
No passing test after the last edit|最近修改后尚无通过的测试|最終編集後に成功したテストなし|마지막 수정 후 통과한 테스트 없음|После правок нет успешных тестов|Ninguna prueba superada tras la última edición
Tests passed|测试通过|テスト成功|테스트 통과|Тесты пройдены|Pruebas superadas
Edit match|编辑匹配项|一致箇所を編集|일치 항목 편집|Изменить совпадение|Editar coincidencia
Keep the same byte count|保持字节数不变|バイト数を維持|바이트 수 유지|Сохраните число байтов|Mantén el número de bytes
Invalid input or over 4096 bytes|输入无效或超过4096字节|入力が無効または4096バイト超|잘못된 입력 또는 4096바이트 초과|Неверный ввод или больше 4096 байт|Entrada no válida o más de 4096 bytes
Further checks needed|需要进一步检查|追加の確認が必要です|추가 확인 필요|Нужна дополнительная проверка|Se necesitan más comprobaciones
Local checks|本地检查|ローカルチェック|로컬 검사|Локальные проверки|Comprobaciones locales
Not checked|未检查|未確認|확인 안 됨|Не проверено|Sin verificar
Tests did not pass|测试未通过|テスト不合格|테스트 실패|Тесты не пройдены|Las pruebas no pasaron
Enter pairs from 00 to FF within this page.|请输入本页范围内的 00–FF 字节对。|ページ内に収まる 00〜FF のペアを入力してください。|현재 페이지 안에 00~FF 쌍을 입력하세요.|Введите пары 00–FF в пределах страницы.|Introduce pares de 00 a FF dentro de esta página.
Overwrite bytes in the project copy. Saving keeps the original beside it as a .bak file.|覆盖项目副本的字节。保存时将原始文件保留在同目录的 .bak 文件中。|プロジェクトのバイトを上書きし、元のファイルを同じ場所に .bak として保存します。|프로젝트 사본의 바이트를 덮어씁니다. 원본은 같은 폴더에 .bak로 보관됩니다.|Изменяет байты в копии проекта. Оригинал сохраняется рядом в файле .bak.|Sobrescribe bytes de la copia del proyecto. Al guardar, se conserva el original al lado como .bak.
Include beta releases|接收测试版|ベータ版も受け取る|베타 버전 받기|Получать бета-версии|Incluir versiones beta
Release notifications|新版本通知|新バージョンの通知|새 버전 알림|Уведомления о версиях|Avisos de nuevas versiones
Push unavailable. In-app checks still work.|推送不可用。仍可在应用内检查。|プッシュ通知は利用できません。アプリ内で確認できます。|푸시를 사용할 수 없습니다. 앱에서 확인할 수 있습니다.|Push недоступен. Проверяйте обновления в приложении.|Push no disponible. Puedes consultar en la app.
Share stability statistics|分享稳定性统计|安定性の統計を共有|안정성 통계 공유|Делиться статистикой стабильности|Compartir estadísticas de estabilidad
Shares a random installation ID, device family, iOS, app version and crash counts. No source code.|发送随机安装标识、设备类型、iOS 和应用版本及崩溃次数。不发送源代码。|ランダムなインストールID、端末の種類、iOS、アプリのバージョン、クラッシュ数を送信します。ソースコードは含みません。|임의 설치 ID, 기기 유형, iOS, 앱 버전 및 충돌 횟수를 전송합니다. 소스 코드는 제외됩니다.|Передаются случайный ID установки, тип устройства, iOS, версия приложения и число сбоев. Без исходного кода.|Comparte un ID aleatorio, tipo de dispositivo, iOS, versión de la app y número de fallos. Sin código fuente.
Retry device sync|重试设备同步|端末の同期を再試行|기기 동기화 재시도|Повторить синхронизацию устройства|Reintentar sincronización del dispositivo
Save verified IPA|保存已验证的 IPA|検証済みIPAを保存|검증된 IPA 저장|Сохранить проверенный IPA|Guardar IPA verificado
Download and verify SHA-256|下载并验证 SHA-256|ダウンロードしてSHA-256を確認|다운로드 및 SHA-256 검증|Скачать и проверить SHA-256|Descargar y verificar SHA-256
Could not download or verify IPA.|无法下载或验证 IPA。|IPAをダウンロードまたは検証できませんでした。|IPA 다운로드 또는 검증 실패|Не удалось скачать или проверить IPA.|No se pudo descargar o verificar el IPA.
Above the limit, edit in 256 KiB pages. Files over 200 MiB are read-only. Use pages when memory is limited.|超过限制时，每页编辑 256 KiB。超过 200 MiB 的文件只读。内存不足时请使用分页。|上限超過時は 256 KiB ごとに編集します。200 MiB 超は読み取り専用です。メモリ不足時はページを使用してください。|한도 초과 시 256 KiB 단위로 편집합니다. 200 MiB 초과는 읽기 전용입니다. 메모리가 부족하면 페이지를 사용하세요.|Выше лимита редактируйте по 256 КиБ. Свыше 200 МиБ только чтение. При нехватке памяти используйте страницы.|Por encima del límite, edita por páginas de 256 KiB. Más de 200 MiB solo lectura. Usa páginas si hay poca memoria.
Automatically open files within the limit|自动打开限制内的文件|上限以内のファイルを自動で開く|한도 내 파일 자동 열기|Автоматически открывать файлы в пределах лимита|Abrir automáticamente archivos dentro del límite
Close without saving?|不保存就关闭？|保存せず閉じますか？|저장하지 않고 닫을까요?|Закрыть без сохранения?|¿Cerrar sin guardar?
Discard changes|放弃更改|変更を破棄|변경 사항 버리기|Отменить изменения|Descartar cambios
Find in file or #line|在文件中查找或输入 #行号|ファイル内検索または #行番号|파일 검색 또는 #행 번호|Поиск в файле или #строка|Buscar en archivo o #línea
Full editor|完整编辑|全体を編集|전체 편집|Редактирование целиком|Editor completo
Keep a copy before the last save|保留上次保存前的副本|直前の保存前のコピーを保持|최근 저장 전 사본 유지|Оставить копию до последнего сохранения|Guardar copia previa al último guardado
Large files|大文件|大きなファイル|큰 파일|Большие файлы|Archivos grandes
Pages|分页|ページ|페이지|Страницы|Páginas
Save before searching or changing pages.|请先保存再搜索或翻页。|検索やページ切替の前に保存してください。|검색 또는 페이지 이동 전에 저장하세요.|Перед поиском или сменой страницы сохраните изменения.|Guarda antes de buscar o cambiar de página.
Syntax highlighting up to 10 MiB|语法高亮至 10 MiB|10 MiB まで構文を強調|10 MiB까지 구문 강조|Подсветка синтаксиса до 10 МиБ|Resaltado de sintaxis hasta 10 MiB
Choose another base or use Upload to existing repository to create a branch.|选择其他目标分支，或使用上传到现有仓库创建分支。|別のベースを選択するか、既存のリポジトリへのアップロードでブランチを作成してください。|다른 기본 브랜치를 선택하거나 기존 저장소에 업로드하여 브랜치를 만드세요.|Выберите другую базу или создайте ветку при загрузке в существующий репозиторий.|Elige otra base o crea una rama al subir a un repositorio existente.
Connect to an SSH host with Luau to run this file.|连接已安装 Luau 的 SSH 主机来运行此文件。|Luau のある SSH ホストに接続してください。|Luau가 있는 SSH 호스트에 연결하세요.|Подключитесь по SSH к хосту с Luau.|Conéctate por SSH a un servidor con Luau.
Each turn can use quota or credits. This limit applies to future Agent runs.|每轮可能消耗配额或点数。此限制适用于后续的智能体任务。|各ターンで利用枠やクレジットを消費する場合があります。今後のエージェント実行に適用されます。|각 턴마다 할당량이나 크레딧을 사용할 수 있습니다. 이후 에이전트 실행에 적용됩니다.|Каждый шаг может расходовать квоту или кредиты. Лимит применяется к будущим запускам агента.|Cada turno puede consumir cuota o créditos. El límite se aplica a futuras ejecuciones del agente.
Increase Agent budget?|增加智能体轮数？|エージェントの上限を増やしますか？|에이전트 한도를 늘릴까요?|Увеличить лимит агента?|¿Aumentar el límite del agente?
Install via SSH|通过 SSH 安装|SSH でインストール|SSH로 설치|Установить по SSH|Instalar por SSH
Installed. Run again over SSH.|安装完成。请通过 SSH 重新运行。|インストール済み。SSH で再実行してください。|설치 완료. SSH로 다시 실행하세요.|Установлено. Запустите снова по SSH.|Instalado. Ejecuta de nuevo por SSH.
Use pip to install this package and dependencies in a project environment on the SSH host.|使用 pip 在 SSH 主机的项目环境中安装此包及依赖项。|SSH ホストのプロジェクト環境に pip でパッケージと依存関係を入れます。|SSH 호스트의 프로젝트 환경에 pip로 패키지와 의존성을 설치합니다.|Установить пакет и зависимости через pip в среду проекта на SSH-хосте.|Usa pip para instalar el paquete y sus dependencias en el entorno del proyecto en el servidor SSH.
Branch created, PR failed|分支已创建，PR 创建失败|ブランチ作成済み、PR 作成失敗|브랜치 생성 완료, PR 생성 실패|Ветка создана, ошибка PR|Rama creada, falló el PR
Cannot read file|无法读取文件|ファイルを読み込めません|파일을 읽을 수 없습니다|Не удалось прочитать файл|No se puede leer el archivo
Check Lua, require paths and modules. Luau requires a separate runtime.|检查 Lua、require 路径和模块。Luau 需要单独的运行时。|Lua、require のパスとモジュールを確認してください。Luau には別のランタイムが必要です。|Lua, require 경로와 모듈을 확인하세요. Luau에는 별도 런타임이 필요합니다.|Проверьте Lua, пути require и модули. Для Luau нужна отдельная среда.|Comprueba Lua, las rutas de require y los módulos. Luau requiere otro entorno.
Choose files|选择文件|ファイルを選択|파일 선택|Выбрать файлы|Elegir archivos
Choose folder|选择文件夹|フォルダを選択|폴더 선택|Выбрать папку|Elegir carpeta
Choose repository|选择仓库|リポジトリを選択|저장소 선택|Выбрать репозиторий|Elegir repositorio
Confirm upload|确认上传|アップロードを確認|업로드 확인|Подтвердить загрузку|Confirmar subida
Destination folder (optional)|目标文件夹（可选）|保存先フォルダ（任意）|대상 폴더(선택)|Целевая папка (необязательно)|Carpeta de destino (opcional)
Existing repository|现有仓库|既存のリポジトリ|기존 저장소|Существующий репозиторий|Repositorio existente
Extracting…|正在解压…|展開中…|압축 푸는 중…|Распаковка…|Extrayendo…
Hide pending sync banner|隐藏待同步横幅|同期待ちのバナーを隠す|동기화 대기 배너 숨기기|Скрыть баннер синхронизации|Ocultar aviso de sincronización
Invalid UTF-8|无效的 UTF-8|無効な UTF-8|잘못된 UTF-8|Неверный UTF-8|UTF-8 no válido
Invalid data|无效数据|無効なデータ|잘못된 데이터|Неверные данные|Datos no válidos
Invalid hex|无效的十六进制值|無効な16進数|잘못된 16진수|Неверное значение HEX|Hexadecimal no válido
Matching paths will be replaced on the new branch. The base branch stays unchanged.|新分支中相同路径的文件将被替换。基础分支保持不变。|新しいブランチで同じパスのファイルを置き換えます。元のブランチは変わりません。|새 브랜치에서 동일한 경로의 파일을 교체합니다. 기본 브랜치는 유지됩니다.|Файлы с тем же путём заменятся в новой ветке. Исходная ветка не изменится.|Se reemplazarán las rutas coincidentes en la rama nueva. La rama base no cambiará.
Missing Python module. Check requirements.txt, project paths and the selected runtime. For third-party packages use an SSH virtual environment.|缺少 Python 模块。检查 requirements.txt、项目路径和运行环境。第三方包可使用 SSH 虚拟环境。|Python モジュールがありません。requirements.txt、パス、実行環境を確認してください。外部パッケージには SSH の仮想環境を使います。|Python 모듈이 없습니다. requirements.txt, 경로와 런타임을 확인하세요. 외부 패키지는 SSH 가상 환경을 사용하세요.|Нет модуля Python. Проверьте requirements.txt, пути и среду. Для сторонних пакетов используйте виртуальную среду по SSH.|Falta un módulo de Python. Revisa requirements.txt, las rutas y el entorno. Para paquetes externos usa un entorno virtual por SSH.
New branch|新建分支|新しいブランチ|새 브랜치|Новая ветка|Nueva rama
No changes|无更改|変更なし|변경 사항 없음|Нет изменений|Sin cambios
Offset out of range|偏移量超出范围|オフセットが範囲外です|오프셋 범위 초과|Смещение вне диапазона|Desplazamiento fuera de rango
Pause queueing for this project|暂停此项目的同步排队|このプロジェクトのキュー追加を一時停止|이 프로젝트의 대기열 추가 일시 정지|Приостановить очередь проекта|Pausar cola del proyecto
Preparing workspace…|正在准备工作区…|ワークスペースを準備中…|작업 공간 준비 중…|Подготовка проекта…|Preparando el proyecto…
Saved files only · hidden files skipped · UTF-8 + Binary · 500 files, 2 MB each, 10 MB total.|仅已保存文件 · 跳过隐藏文件 · UTF-8 + 二进制 · 500 个文件，每个 2 MB，共 10 MB。|保存済みのみ · 隠しファイルを除外 · UTF-8 + バイナリ · 500 件、各 2 MB、計 10 MB。|저장된 파일만 · 숨김 파일 제외 · UTF-8 + 바이너리 · 500개, 각 2 MB, 총 10 MB.|Только сохранённые, без скрытых · UTF-8 + двоичные файлы · 500 файлов, по 2 МБ, всего 10 МБ.|Solo guardados · sin archivos ocultos · UTF-8 + binarios · 500 archivos, 2 MB cada uno, 10 MB en total.
Show pending sync banner|显示待同步横幅|同期待ちのバナーを表示|동기화 대기 배너 표시|Показать баннер синхронизации|Mostrar aviso de sincronización
Upload to existing repository|上传到现有仓库|既存のリポジトリにアップロード|기존 저장소에 업로드|Загрузить в существующий репозиторий|Subir al repositorio existente
Verifying session…|正在验证会话…|セッションを確認中…|세션 확인 중…|Проверка сеанса…|Verificando sesión…
Your coding workspace|你的编程工作区|開発ワークスペース|개발 작업 공간|Рабочая область разработки|Tu entorno de desarrollo
Sign in to 3012|登录 3012|3012 にログイン|3012 로그인|Войти в 3012|Iniciar sesión en 3012
Create account|创建账户|アカウントを作成|계정 만들기|Создать аккаунт|Crear cuenta
Sign out|退出登录|ログアウト|로그아웃|Выйти|Cerrar sesión
Connecting…|正在连接…|接続中…|연결 중…|Подключение…|Conectando…
Retry|重试|再試行|다시 시도|Повторить|Reintentar
Use the official 3012 server|使用 3012 官方服务器|3012 公式サーバーを使う|3012 공식 서버 사용|Использовать сервер 3012|Usar el servidor oficial de 3012
Verify device owner|验证设备所有者|端末の所有者を確認|기기 소유자 확인|Подтвердить владельца устройства|Verificar propietario del dispositivo
Account changed. Continue only to share local projects, history and keys on this device.|已切换账户。仅在同意共享本机的项目、历史记录和密钥时继续。|アカウントが変わりました。この端末のプロジェクト、履歴、鍵を共有する場合のみ続行してください。|계정이 변경되었습니다. 이 기기의 프로젝트, 기록, 키를 공유하려는 경우에만 계속하세요.|Аккаунт изменён. Продолжайте, только если хотите поделиться локальными проектами, историей и ключами.|Has cambiado de cuenta. Continúa solo si quieres compartir proyectos, historial y claves locales.
Connect to verify your session.|请联网验证会话。|セッションの確認には接続が必要です。|세션 확인을 위해 연결하세요.|Подключитесь для проверки сеанса.|Conéctate para verificar tu sesión.
Reopen closed tab|重新打开已关闭的标签页|閉じたタブを再度開く|닫은 탭 다시 열기|Открыть закрытую вкладку|Reabrir pestaña
Open folder|打开文件夹|フォルダを開く|폴더 열기|Открыть папку|Abrir carpeta
Open file|打开文件|ファイルを開く|파일 열기|Открыть файл|Abrir archivo
Import ZIP|导入 ZIP|ZIP を読み込む|ZIP 가져오기|Импорт ZIP|Importar ZIP
Connect GitHub and clone|连接 GitHub 并克隆|GitHub に接続してクローン|GitHub 연결 및 복제|Подключить GitHub и клонировать|Conectar GitHub y clonar
Open sidebar|打开侧边栏|サイドバーを開く|사이드바 열기|Открыть боковую панель|Abrir panel lateral
Command palette|命令面板|コマンドパレット|명령 팔레트|Палитра команд|Paleta de comandos
Sync with PC|与电脑同步|PC と同期|PC와 동기화|Синхронизация с ПК|Sincronizar con PC
Developer tools|开发者工具|開発者ツール|개발자 도구|Инструменты разработчика|Herramientas de desarrollo
Settings and info|设置与信息|設定と情報|설정 및 정보|Настройки и сведения|Ajustes e información
Scope|范围|範囲|범위|Область|Ámbito
All|全部|すべて|전체|Все|Todo
Commands|命令|コマンド|명령|Команды|Comandos
Files|文件|ファイル|파일|Файлы|Archivos
No results|没有结果|結果なし|결과 없음|Нет результатов|Sin resultados
Reset|重置|リセット|초기화|Сбросить|Restablecer
Type a command or file name...|输入命令或文件名…|コマンドまたはファイル名を入力…|명령 또는 파일 이름 입력…|Введите команду или имя файла…|Escribe un comando o archivo…
What would you like to do?|你想做什么？|何をしますか？|무엇을 할까요?|Что хотите сделать?|¿Qué quieres hacer?
Trace impact|分析影响|影響を調べる|영향 분석|Анализ влияния|Analizar impacto
Explain code|解释代码|コードを解説|코드 설명|Объяснить код|Explicar código
Find & fix bugs|查找并修复错误|バグを検出して修正|버그 찾기 및 수정|Найти и исправить ошибки|Buscar y corregir errores
Review Git|检查 Git 更改|Git の変更をレビュー|Git 변경 검토|Проверить изменения Git|Revisar cambios de Git
Capture Preview UI|截取预览界面|プレビューを撮影|미리보기 캡처|Снимок предпросмотра|Capturar vista previa
Refactor|重构|リファクタリング|리팩터링|Рефакторинг|Refactorizar
Write tests|编写测试|テストを作成|테스트 작성|Написать тесты|Escribir pruebas
Fix Until Green|修复至测试通过|テスト合格まで修正|테스트 통과까지 수정|Исправлять до прохождения тестов|Corregir hasta pasar las pruebas
Chat History|聊天记录|チャット履歴|채팅 기록|История чатов|Historial de chats
New Chat|新建聊天|新しいチャット|새 채팅|Новый чат|Nuevo chat
Switch to Split View|切换至分屏|分割表示に切り替え|분할 보기로 전환|Разделить экран|Dividir pantalla
Expand Full Screen|全屏显示|全画面にする|전체 화면|На весь экран|Pantalla completa
Minimize (Agent continues in background)|最小化（助手在后台运行）|最小化（バックグラウンドで続行）|최소화(백그라운드 실행)|Свернуть (агент продолжит работу)|Minimizar (el agente seguirá activo)
Return to Code Editor|返回编辑器|エディタに戻る|편집기로 돌아가기|Вернуться в редактор|Volver al editor
Providers|服务商|プロバイダー|공급자|Провайдеры|Proveedores
Quick Switch Model|快速切换模型|モデルの切り替え|모델 빠른 전환|Быстрая смена модели|Cambiar modelo
Quotas & Tools|配额与工具|利用枠とツール|한도 및 도구|Лимиты и инструменты|Cuotas y herramientas
Tokens & Quotas|令牌与配额|トークンと利用枠|토큰 및 한도|Токены и лимиты|Tokens y cuotas
Compact Context|压缩上下文|コンテキストを圧縮|컨텍스트 압축|Сжать контекст|Comprimir contexto
AI Memory (Global / Project)|AI 记忆（全局 / 项目）|AI メモリ（全体 / プロジェクト）|AI 메모리(전체 / 프로젝트)|Память ИИ (общая / проект)|Memoria de IA (global / proyecto)
Project Memory & Checkpoints|项目记忆与还原点|プロジェクトメモリと復元ポイント|프로젝트 메모리 및 체크포인트|Память проекта и точки восстановления|Memoria y puntos de restauración
AI Settings & MCP|AI 设置与 MCP|AI 設定と MCP|AI 설정 및 MCP|Настройки ИИ и MCP|Ajustes de IA y MCP
Ask|提问|質問|질문|Спросить|Preguntar
Plan|计划|計画|계획|План|Plan
Agent|智能体|エージェント|에이전트|Агент|Agente
Type next message to queue…|输入下一条消息加入队列…|次のメッセージを入力…|대기열에 추가할 메시지 입력…|Сообщение в очередь…|Añade un mensaje a la cola…
Message, /skill, or @file…|输入消息、/skill 或 @file…|メッセージ、/skill、@file…|메시지, /skill 또는 @file…|Сообщение, /skill или @file…|Mensaje, /skill o @file…
Describe feature to architect & plan…|描述要规划的功能…|計画する機能を説明…|계획할 기능 설명…|Опишите новую функцию…|Describe la función que quieres planificar…
Describe a coding task (/fix, @file, image)…|描述编程任务（/fix、@file、图片）…|開発タスクを入力（/fix、@file、画像）…|개발 작업 입력(/fix, @file, 이미지)…|Опишите задачу (/fix, @file, изображение)…|Describe la tarea (/fix, @file, imagen)…
Cancel|取消|キャンセル|취소|Отмена|Cancelar
Close|关闭|閉じる|닫기|Закрыть|Cerrar
Done|完成|完了|완료|Готово|Listo
Save|保存|保存|저장|Сохранить|Guardar
Open|打开|開く|열기|Открыть|Abrir
Clear|清空|クリア|지우기|Очистить|Limpiar
Copy|复制|コピー|복사|Копировать|Copiar
Apply|应用|適用|적용|Применить|Aplicar
Run|运行|実行|실행|Запустить|Ejecutar
Create|创建|作成|만들기|Создать|Crear
Search|搜索|検索|검색|Поиск|Buscar
Refresh|刷新|更新|새로고침|Обновить|Actualizar
Share|分享|共有|공유|Поделиться|Compartir
Delete|删除|削除|삭제|Удалить|Eliminar
Edit|编辑|編集|편집|Изменить|Editar
Settings|设置|設定|설정|Настройки|Ajustes
Language|语言|言語|언어|Язык|Idioma
Thinking…|思考中…|思考中…|생각 중…|Размышляю…|Pensando…
Processing…|处理中…|処理中…|처리 중…|Обработка…|Procesando…
Connect|连接|接続|연결|Подключить|Conectar
Disconnect|断开连接|切断|연결 끊기|Отключить|Desconectar
Offline|离线|オフライン|오프라인|Не в сети|Sin conexión
Active|已启用|有効|활성|Активно|Activo
Export|导出|書き出す|내보내기|Экспорт|Exportar
Manage|管理|管理|관리|Управление|Gestionar
Project Agent|项目助手|プロジェクトエージェント|프로젝트 에이전트|Агент проекта|Agente del proyecto
Run on VPS?|在 VPS 上运行？|VPS で実行しますか？|VPS에서 실행할까요?|Запустить на VPS?|¿Ejecutar en VPS?
Restore checkpoint?|恢复还原点？|復元しますか？|체크포인트를 복원할까요?|Восстановить контрольную точку?|¿Restaurar este punto?
Project memory follows model switches.|切换模型时会附加项目记忆。|モデルを切り替えてもプロジェクトメモリを共有します。|모델을 변경해도 프로젝트 메모리가 전달됩니다.|Память проекта передаётся при смене модели.|La memoria del proyecto se comparte al cambiar de modelo.
Goal|目标|目標|목표|Цель|Objetivo
Decisions|决策|決定事項|결정 사항|Решения|Decisiones
Notes|笔记|メモ|메모|Заметки|Notas
Saved|已保存|保存済み|저장됨|Сохранено|Guardado
Save memory|保存记忆|メモリを保存|메모리 저장|Сохранить память|Guardar memoria
Multi-file checkpoints|多文件还原点|複数ファイルの復元ポイント|여러 파일 체크포인트|Точки восстановления файлов|Puntos de restauración de archivos
A checkpoint is created before applying AI changes.|应用 AI 更改前会创建还原点。|AI の変更を適用する前に復元ポイントを作成します。|AI 변경 사항 적용 전에 체크포인트가 생성됩니다.|Перед применением изменений ИИ создаётся точка восстановления.|Se crea un punto de restauración antes de aplicar cambios de IA.
Restore batch|整批恢复|一括復元|일괄 복원|Восстановить всё|Restaurar lote
SSH test|SSH 测试|SSH テスト|SSH 테스트|Проверка SSH|Prueba SSH
SSH disconnected|SSH 未连接|SSH 未接続|SSH 연결 끊김|SSH отключён|SSH desconectado
Runs a copy on the VPS as your SSH user for up to 180 seconds. Cache, .env and some key files are excluded. Review the source before sending and approve dependency installation commands.|以你的 SSH 用户在 VPS 上运行副本，最长 180 秒。排除缓存、.env 和部分密钥。发送前请检查代码，并确认依赖安装命令。|SSH ユーザーとして VPS でコピーを最長 180 秒実行します。キャッシュ、.env、一部の鍵を除外します。送信前にコードを確認し、依存関係のインストールコマンドを承認してください。|SSH 계정으로 VPS에서 복사본을 최대 180초 실행합니다. 캐시, .env, 일부 키 파일을 제외합니다. 전송 전에 코드를 검토하고 의존성 설치 명령을 승인하세요.|Копия запускается на VPS от имени пользователя SSH на срок до 180 секунд. Исключаются кеш, .env и некоторые ключи. Проверьте код перед отправкой и одобрите команды установки зависимостей.|Ejecuta una copia en el VPS como usuario SSH durante 180 segundos como máximo. Se excluyen la caché, .env y algunas claves. Revisa el código antes de enviarlo y aprueba los comandos de instalación de dependencias.
Send result to Agent|将结果发送给助手|結果をエージェントに送る|에이전트로 결과 보내기|Отправить результат агенту|Enviar resultado al agente
Running…|运行中…|実行中…|실행 중…|Выполняется…|Ejecutando…
Review and run|审核并运行|確認して実行|검토 후 실행|Проверить и запустить|Revisar y ejecutar
Exit code|退出码|終了コード|종료 코드|Код выхода|Código de salida
Recent evidence|近期记录|最近の記録|최근 기록|Последние результаты|Resultados recientes
Restore|恢复|復元|복원|Восстановить|Restaurar
Newer edits are protected by conflict checks.|如有冲突，将保留较新的更改。|競合時は新しい変更が保護されます。|충돌 시 최신 변경 사항이 보호됩니다.|При конфликте новые правки сохраняются.|Las ediciones recientes se conservan si hay conflictos.
Recovery available|可恢复|復元可能|복원 가능|Доступно восстановление|Restauración disponible
Applied|已应用|適用済み|적용됨|Применено|Aplicado
Restored|已恢复|復元済み|복원됨|Восстановлено|Restaurado
Yesterday|昨天|昨日|어제|Вчера|Ayer
Search chats…|搜索聊天…|チャットを検索…|채팅 검색…|Искать чаты…|Buscar chats…
No chats yet|暂无聊天|まだチャットはありません|아직 채팅 없음|Пока нет чатов|Aún no hay chats
No matching chats|没有匹配的聊天|一致するチャットなし|일치하는 채팅 없음|Чаты не найдены|No se encontraron chats
Pinned|已置顶|固定済み|고정됨|Закреплённые|Fijados
Recent|最近|最近|최근|Недавние|Recientes
Unpin|取消置顶|固定を解除|고정 해제|Открепить|Desfijar
Pin|置顶|固定|고정|Закрепить|Fijar
Rename|重命名|名前を変更|이름 변경|Переименовать|Renombrar
Chat title…|聊天标题…|チャット名…|채팅 제목…|Название чата…|Título del chat…
Save Title|保存标题|タイトルを保存|제목 저장|Сохранить название|Guardar título
Cancel Rename|取消重命名|名前の変更を取消|이름 변경 취소|Отменить переименование|Cancelar cambio
msgs|条消息|件|개|сообщ.|mensajes
Pin Chat|置顶聊天|チャットを固定|채팅 고정|Закрепить чат|Fijar chat
Export Markdown (.md)|导出 Markdown (.md)|Markdown 書き出し (.md)|Markdown 내보내기 (.md)|Экспорт Markdown (.md)|Exportar Markdown (.md)
Delete Chat|删除聊天|チャットを削除|채팅 삭제|Удалить чат|Eliminar chat
AI Memory|AI 记忆|AI メモリ|AI 메모리|Память ИИ|Memoria de IA
Export Current Chat|导出当前聊天|現在のチャットを書き出す|현재 채팅 내보내기|Экспорт текущего чата|Exportar chat actual
Tokens & Quotas (Hourly / Weekly)|令牌与配额（每小时 / 每周）|トークンと利用枠（時間 / 週）|토큰 및 한도(시간 / 주)|Токены и лимиты (час / неделя)|Tokens y cuotas (hora / semana)
AI Settings & MCP Servers|AI 设置与 MCP 服务器|AI 設定と MCP サーバー|AI 설정 및 MCP 서버|Настройки ИИ и серверы MCP|Ajustes de IA y servidores MCP
Manage '/' Skills|管理 / 技能|/ スキルを管理|/ 스킬 관리|Управление навыками /|Gestionar habilidades /
Context|上下文|コンテキスト|컨텍스트|Контекст|Contexto
Compact Context (/compact)|压缩上下文 (/compact)|コンテキストを圧縮 (/compact)|컨텍스트 압축 (/compact)|Сжать контекст (/compact)|Comprimir contexto (/compact)
Routing & Runtime|路由与运行|ルーティングと実行|라우팅 및 실행|Маршрутизация и запуск|Enrutamiento y ejecución
Background Agent Keep-Alive|保持助手后台运行|バックグラウンド実行を維持|백그라운드 실행 유지|Поддерживать фоновую работу|Mantener activo el agente en segundo plano
Smart Routing (Locked on Business)|智能路由（商务版锁定）|スマートルーティング（Business 固定）|스마트 라우팅(Business 고정)|Умная маршрутизация (Business)|Enrutamiento inteligente (fijo en Business)
Smart Model Routing|智能模型路由|モデルの自動選択|스마트 모델 라우팅|Автовыбор модели|Selección inteligente de modelo
Auto-Verify & Self-Heal|自动验证和修复|自動検証と修正|자동 검증 및 수정|Автопроверка и исправление|Verificación y corrección automáticas
Auto-Fallback on 429/503|遇到 429/503 自动切换|429/503 で自動切り替え|429/503 시 자동 전환|Автозамена при 429/503|Alternativa automática ante 429/503
Check Latest Models|检查最新模型|最新モデルを確認|최신 모델 확인|Проверить новые модели|Buscar modelos nuevos
Export Chat (.md)|导出聊天 (.md)|チャットを書き出す (.md)|채팅 내보내기 (.md)|Экспорт чата (.md)|Exportar chat (.md)
Clear This Chat|清空当前聊天|このチャットを消去|현재 채팅 지우기|Очистить чат|Vaciar chat
Select Provider, Model, and Quotas|选择服务商、模型和配额|プロバイダー、モデル、利用枠を選択|공급자, 모델, 한도 선택|Выбрать провайдера, модель и лимиты|Elegir proveedor, modelo y cuotas
ChatGPT Workspaces (Isolated)|ChatGPT 工作区（隔离）|ChatGPT ワークスペース（分離）|ChatGPT 작업 공간(격리)|Изолированные рабочие области ChatGPT|Espacios aislados de ChatGPT
Codex Workspaces (Isolated)|Codex 工作区（隔离）|Codex ワークスペース（分離）|Codex 작업 공간(격리)|Изолированные рабочие области Codex|Espacios aislados de Codex
Manage Accounts & Workspaces…|管理账户和工作区…|アカウントとワークスペースを管理…|계정 및 작업 공간 관리…|Управление аккаунтами и проектами…|Gestionar cuentas y espacios…
Paste Image|粘贴图片|画像を貼り付け|이미지 붙여넣기|Вставить изображение|Pegar imagen
Paste Image from Clipboard|从剪贴板粘贴图片|クリップボードの画像を貼り付け|클립보드 이미지 붙여넣기|Вставить изображение из буфера|Pegar imagen del portapapeles
Disable Autonomous Fix Loop|关闭自动修复循环|自動修正ループを停止|자동 수정 반복 끄기|Отключить цикл исправлений|Desactivar ciclo de corrección
Disable Auto-Speak Replies|关闭自动朗读|自動読み上げを停止|자동 읽기 끄기|Отключить озвучивание|Desactivar lectura automática
Dismiss Keyboard|收起键盘|キーボードを閉じる|키보드 닫기|Скрыть клавиатуру|Ocultar teclado
Queue|排队|キュー|대기열|Очередь|Cola
Enqueue Prompt|加入队列|キューに追加|대기열에 추가|Добавить в очередь|Añadir a la cola
Stop Generation|停止生成|生成を停止|생성 중지|Остановить генерацию|Detener generación
Send Message|发送消息|メッセージを送信|메시지 보내기|Отправить сообщение|Enviar mensaje
Annotate Image|标注图片|画像に注釈|이미지에 주석 추가|Пометки на изображении|Anotar imagen
Remove Image|移除图片|画像を削除|이미지 제거|Убрать изображение|Quitar imagen
Capturing…|截图中…|撮影中…|캡처 중…|Съёмка…|Capturando…
Images & Visuals|图像与界面|画像と画面|이미지 및 화면|Изображения и интерфейс|Imágenes e interfaz
Images|图片|画像|이미지|Изображения|Imágenes
Image limit|图片上限|画像の上限|이미지 한도|Лимит изображений|Límite de imágenes
Attached images|已附加图片|添付画像|첨부 이미지|Прикреплено изображений|Imágenes adjuntas
Photo Library|照片图库|写真ライブラリ|사진 보관함|Галерея|Fototeca
Take Photo|拍照|写真を撮る|사진 촬영|Сделать фото|Tomar foto
Capture Live Web Preview|截取网页预览|ウェブプレビューを撮影|웹 미리보기 캡처|Снимок веб-просмотра|Capturar vista previa web
Code Context|代码上下文|コードのコンテキスト|코드 컨텍스트|Контекст кода|Contexto del código
Active File|当前文件|現在のファイル|현재 파일|Активный файл|Archivo activo
Attach File (@file)|附加文件 (@file)|ファイルを添付 (@file)|파일 첨부 (@file)|Прикрепить файл (@file)|Adjuntar archivo (@file)
Selected Code (@selection)|选中代码 (@selection)|選択したコード (@selection)|선택한 코드 (@selection)|Выделенный код (@selection)|Código seleccionado (@selection)
Diagnostics (@problems)|诊断 (@problems)|診断 (@problems)|진단 (@problems)|Диагностика (@problems)|Diagnóstico (@problems)
Terminal Output (@terminal)|终端输出 (@terminal)|ターミナル出力 (@terminal)|터미널 출력 (@terminal)|Вывод терминала (@terminal)|Salida del terminal (@terminal)
Git Diff (@git)|Git 更改 (@git)|Git 差分 (@git)|Git 변경 사항 (@git)|Изменения Git (@git)|Cambios de Git (@git)
Commands & Skills (/)|命令与技能 (/)|コマンドとスキル (/)|명령 및 스킬 (/)|Команды и навыки (/)|Comandos y habilidades (/)
Automation & Voice|自动化与语音|自動化と音声|자동화 및 음성|Автоматизация и голос|Automatización y voz
Autonomous Fix Loop|自动修复循环|自動修正ループ|자동 수정 반복|Цикл автоисправления|Ciclo de corrección automática
Auto-Speak Replies (TTS)|自动朗读回复 (TTS)|回答を読み上げる (TTS)|답변 자동 읽기 (TTS)|Озвучивать ответы (TTS)|Leer respuestas (TTS)
Attach Image or Context|附加图片或上下文|画像やコンテキストを添付|이미지 또는 컨텍스트 첨부|Добавить изображение или контекст|Adjuntar imagen o contexto
Select Chat, Plan, or Agent Mode|选择聊天、计划或助手模式|チャット、計画、エージェントを選択|채팅, 계획 또는 에이전트 선택|Выбрать чат, план или агента|Seleccionar chat, plan o agente
Reasoning Effort|推理强度|推論の強度|추론 강도|Глубина рассуждения|Esfuerzo de razonamiento
Select AI Reasoning Effort|选择推理强度|推論の強度を選択|추론 강도 선택|Выбрать глубину рассуждения|Elegir esfuerzo de razonamiento
Action Permissions (L0–L3)|操作权限 (L0–L3)|操作権限 (L0–L3)|작업 권한 (L0–L3)|Разрешения (L0–L3)|Permisos (L0–L3)
Max Autonomous Turns|最大自动轮数|自動実行の上限|최대 자동 실행 횟수|Лимит автошагов|Máximo de turnos autónomos
turns|轮|回|회|шагов|turnos
Post-Edit Verification|修改后验证|編集後の検証|수정 후 검증|Проверка после правок|Verificación tras editar
Revoke Session Tool Grants|撤销本次会话工具权限|セッションのツール権限を取り消す|세션 도구 권한 취소|Отозвать права инструментов|Revocar permisos de la sesión
Agent Permission Level|助手权限级别|エージェントの権限|에이전트 권한 수준|Уровень доступа агента|Permisos del agente
Voice Dictation|语音输入|音声入力|음성 입력|Диктовка|Dictado
Project Memory|项目记忆|プロジェクトメモリ|프로젝트 메모리|Память проекта|Memoria del proyecto
Checkpoints|还原点|復元ポイント|체크포인트|Точки восстановления|Puntos de restauración
SSH Test & VPS|SSH 测试与 VPS|SSH テストと VPS|SSH 테스트 및 VPS|Проверка SSH и VPS|Prueba SSH y VPS
AI & MCP Settings|AI 和 MCP 设置|AI と MCP の設定|AI 및 MCP 설정|Настройки ИИ и MCP|Ajustes de IA y MCP
Switch Model|切换模型|モデルを切り替え|모델 전환|Сменить модель|Cambiar modelo
New Skill|新建技能|スキルを作成|새 스킬|Новый навык|Nueva habilidad
Could not capture Live Web Preview — open web preview first.|请先打开网页预览再截图。|先にウェブプレビューを開いてください。|웹 미리보기를 먼저 여세요.|Сначала откройте веб-просмотр.|Abre primero la vista previa web.
No image found in clipboard.|剪贴板中没有图片。|クリップボードに画像がありません。|클립보드에 이미지가 없습니다.|В буфере нет изображения.|No hay imagen en el portapapeles.
Queued prompts are text-only — remove attached images to queue now, or wait for the current turn to finish to send with images.|队列仅支持文本。请移除图片或等待当前回复完成。|キューはテキスト専用です。画像を外すか、現在の処理が終わるまでお待ちください。|대기열은 텍스트만 지원합니다. 이미지를 제거하거나 현재 작업이 끝날 때까지 기다리세요.|В очереди допустим только текст. Уберите изображения или дождитесь завершения запроса.|La cola solo admite texto. Quita las imágenes o espera a que termine el turno.
Level 0: Read-Only (Plan)|0 级：只读（计划）|レベル 0：読み取り専用|0단계: 읽기 전용|Уровень 0: только чтение|Nivel 0: solo lectura
Level 1: Ask Every Action (Default)|1 级：每次确认（默认）|レベル 1：毎回確認（既定）|1단계: 매번 확인(기본)|Уровень 1: всегда спрашивать|Nivel 1: preguntar siempre
Level 2: Workspace Safe Auto (Checkpointed)|2 级：自动操作（还原点）|レベル 2：復元ポイント付き自動操作|2단계: 체크포인트 자동 작업|Уровень 2: автоматизация с восстановлением|Nivel 2: automático con restauración
Level 3: Full Auto + Guardrails|3 级：全自动（带防护）|レベル 3：保護付き全自動|3단계: 보호 기능 포함 완전 자동|Уровень 3: полный автомат с защитой|Nivel 3: automático con protecciones
Fast Q&A, code walkthroughs, and read-only workspace inspection.|问答与代码解读，只读。|質問とコード解説、読み取り専用。|질문 및 코드 설명, 읽기 전용.|Вопросы и разбор кода без изменений.|Preguntas y análisis de código sin editar.
Inspects codebase and produces an executable step-by-step plan for approval before editing.|分析代码并在修改前提交分步计划。|編集前にコードを調べて計画の承認を求めます。|코드를 분석한 후 수정 전에 계획 승인을 요청합니다.|Проверяет код и предлагает план до внесения правок.|Analiza el código y propone un plan antes de editar.
Autonomous coding loop: read, checkpointed multi-file edits, verify diagnostics/tests, and self-heal.|自动阅读、创建还原点、编辑文件并验证修复。|コードを読み、復元ポイントを作成して編集・検証・修正します。|코드를 읽고 체크포인트 생성 후 수정 및 검증합니다.|Читает, создаёт точки восстановления, редактирует и проверяет код.|Lee, crea puntos de restauración, edita y verifica el código.
Tools used|使用的工具|使用ツール|사용한 도구|Использовано инструментов|Herramientas usadas
Edited files|已修改文件|編集したファイル|수정한 파일|Изменено файлов|Archivos editados
Explain how this file works and highlight any potential pitfalls.|说明此文件的工作原理及潜在问题。|このファイルの仕組みと注意点を説明してください。|이 파일의 동작과 주의점을 설명하세요.|Объясни работу файла и возможные проблемы.|Explica el funcionamiento del archivo y sus riesgos.
/explain Summarize the architecture and key modules of this workspace.|/explain 概述工作区架构和主要模块。|/explain ワークスペースの構成と主要モジュールを要約してください。|/explain 작업 공간 구조와 핵심 모듈을 요약하세요.|/explain Опиши архитектуру и основные модули проекта.|/explain Resume la arquitectura y los módulos principales.
/fix @problems Inspect diagnostics, bugs, and edge cases and propose clean fixes.|/fix @problems 检查诊断、错误和边界情况，提出修复建议。|/fix @problems 診断、バグ、境界条件を確認し、修正を提案してください。|/fix @problems 진단, 버그, 경계 조건을 검토하고 수정안을 제시하세요.|/fix @problems Проверь диагностику, ошибки и крайние случаи. Предложи исправления.|/fix @problems Revisa el diagnóstico, los errores y los casos límite. Propón correcciones.
@git Review the current Git diff for bugs, regressions, and edge cases.|@git 检查当前 Git 差异中的错误、回归和边界情况。|@git 現在の Git 差分のバグ、リグレッション、境界条件を確認してください。|@git 현재 Git 변경의 버그, 회귀, 경계 조건을 검토하세요.|@git Проверь изменения Git на ошибки, регрессии и крайние случаи.|@git Revisa el diff de Git en busca de errores, regresiones y casos límite.
/refactor Clean up and modularize the active file while keeping behavior identical.|/refactor 整理当前文件并拆分模块，保持行为不变。|/refactor 動作を変えずに現在のファイルを整理しモジュール化してください。|/refactor 동작을 유지하며 현재 파일을 정리하고 모듈화하세요.|/refactor Упрости активный файл и раздели его на модули без изменения поведения.|/refactor Organiza y modulariza el archivo activo sin cambiar su comportamiento.
Write comprehensive unit tests covering main flows and edge cases for this file.|为此文件的主要流程和边界情况编写单元测试。|このファイルの主要な処理と境界条件の単体テストを作成してください。|이 파일의 주요 흐름과 경계 조건에 대한 단위 테스트를 작성하세요.|Напиши модульные тесты основных сценариев и граничных случаев файла.|Escribe pruebas unitarias de los flujos principales y casos límite del archivo.
Propose and write high-value unit tests for the core modules in this project.|为核心模块设计并编写重要单元测试。|主要モジュールに必要な単体テストを提案して作成してください。|핵심 모듈의 주요 단위 테스트를 제안하고 작성하세요.|Предложи и напиши важные модульные тесты основных модулей.|Propón y escribe pruebas unitarias clave para los módulos principales.
Inspect all compiler, diagnostic, and test failures in this project, fix them iteratively, and re-verify until everything passes green.|检查编译、诊断和测试错误，逐项修复并重新验证直到全部通过。|コンパイル、診断、テストの問題を確認し、合格するまで修正と検証を繰り返してください。|컴파일, 진단, 테스트 오류를 확인하고 통과할 때까지 수정과 검증을 반복하세요.|Проверь ошибки сборки, диагностики и тестов. Исправляй и проверяй до успешного результата.|Revisa errores de compilación, diagnóstico y pruebas. Corrige y verifica hasta que todo pase.
Use get_file_outline then find_symbol for up to three key symbols. Verify file and line references, explain risks and suggest tests. Do not edit files.|先用 get_file_outline，再对最多三个主要符号使用 find_symbol。核对文件与行号，说明风险并建议测试。不要修改文件。|get_file_outline の後、主要な記号を最大3つ find_symbol で調べ、ファイルと行を確認し、リスクとテスト案を示してください。編集は禁止です。|get_file_outline 후 find_symbol로 핵심 기호 3개까지 조사하세요. 파일과 줄 번호를 확인하고 위험과 테스트를 제안하세요. 파일을 수정하지 마세요.|Используй get_file_outline и find_symbol для трёх ключевых символов максимум. Проверь файлы и строки, опиши риски и предложи тесты. Не меняй файлы.|Usa get_file_outline y luego find_symbol para hasta tres símbolos clave. Comprueba archivos y líneas, explica riesgos y sugiere pruebas. No edites archivos.
/ui Analyze this Live Web Preview screenshot, identify layout/contrast issues, and propose clean UI fixes.|/ui 分析网页截图中的布局和对比度问题，提出改进建议。|/ui ウェブ画面の配置とコントラストを調べ、改善を提案してください。|/ui 웹 화면의 배치와 대비 문제를 분석하고 개선안을 제안하세요.|/ui Проверь снимок экрана на ошибки вёрстки и контраста. Предложи правки.|/ui Analiza la captura web y propón mejoras de diseño y contraste.
Approval Required|需要批准|承認が必要です|승인 필요|Нужно подтверждение|Se requiere aprobación
List Files|列出文件|ファイル一覧|파일 목록|Список файлов|Listar archivos
Read File|读取文件|ファイルを読む|파일 읽기|Чтение файла|Leer archivo
Read Multiple Files|读取多个文件|複数ファイルを読む|여러 파일 읽기|Чтение файлов|Leer varios archivos
Search Code|搜索代码|コード検索|코드 검색|Поиск по коду|Buscar código
Regex Grep|正则搜索|正規表現検索|정규식 검색|Поиск по шаблону|Buscar con expresión regular
Semantic Search|语义搜索|意味検索|의미 검색|Семантический поиск|Búsqueda semántica
Find Symbol|查找符号|シンボル検索|기호 찾기|Поиск символа|Buscar símbolo
Get File Outline|查看文件大纲|ファイル構成を取得|파일 구조 보기|Структура файла|Ver estructura del archivo
Get Diagnostics|读取诊断|診断を取得|진단 가져오기|Диагностика|Obtener diagnóstico
Get Console Logs|读取控制台日志|コンソールログを取得|콘솔 로그 보기|Журнал консоли|Ver registros de consola
Inspect Live Preview|检查实时预览|プレビューを確認|실시간 미리보기 검사|Проверка предпросмотра|Inspeccionar vista previa
Inspect Build Errors|检查构建错误|ビルドエラーを確認|빌드 오류 검사|Ошибки сборки|Revisar errores de compilación
Git Status|Git 状态|Git の状態|Git 상태|Состояние Git|Estado de Git
Git Diff|Git 更改|Git の差分|Git 변경 사항|Изменения Git|Cambios de Git
Git Log|Git 历史|Git 履歴|Git 기록|История Git|Historial de Git
Git Log & Branch|Git 历史与分支|Git 履歴とブランチ|Git 기록 및 브랜치|История и ветка Git|Historial y rama de Git
Update Agent Todo|更新任务|タスクを更新|작업 목록 갱신|Обновить задачи|Actualizar tareas
Delegate Explore|委派调查|調査を委任|탐색 위임|Поручить анализ|Delegar exploración
Patch File|修补文件|パッチを適用|파일 패치|Исправить файл|Aplicar parche
Apply Unified Diff|应用统一差异|統一差分を適用|통합 변경 적용|Применить патч|Aplicar cambios unificados
Multi-File Edit|编辑多个文件|複数ファイルを編集|여러 파일 수정|Изменить файлы|Editar varios archivos
Batch Replace in Project|项目批量替换|プロジェクト内一括置換|프로젝트 일괄 바꾸기|Замена по проекту|Reemplazar en el proyecto
Write File|写入文件|ファイルを書き込む|파일 쓰기|Записать файл|Escribir archivo
Rename / Move File|重命名或移动文件|ファイルの名前変更・移動|파일 이름 변경 또는 이동|Переименовать или переместить|Renombrar o mover archivo
Delete File|删除文件|ファイルを削除|파일 삭제|Удалить файл|Eliminar archivo
Undo Last Checkpoint|还原至上个还原点|前の状態に戻す|이전 체크포인트 복원|Откат к последней точке|Restaurar último punto
Resolve Merge Conflict|解决合并冲突|マージ競合を解決|병합 충돌 해결|Разрешить конфликт|Resolver conflicto
Save Project Memory|保存项目记忆|プロジェクトメモリを保存|프로젝트 메모리 저장|Сохранить память проекта|Guardar memoria del proyecto
Run Local JS|本地运行 JS|ローカルで JS を実行|로컬 JS 실행|Запустить JS локально|Ejecutar JS local
Run Local SQL|本地运行 SQL|ローカルで SQL を実行|로컬 SQL 실행|Запустить SQL локально|Ejecutar SQL local
Run SSH Command|运行 SSH 命令|SSH コマンドを実行|SSH 명령 실행|Выполнить команду SSH|Ejecutar comando SSH
Run Tests|运行测试|テストを実行|테스트 실행|Запустить тесты|Ejecutar pruebas
Run Project Tests|运行项目测试|プロジェクトテストを実行|프로젝트 테스트 실행|Запустить тесты проекта|Ejecutar pruebas del proyecto
Trigger Theos Build|启动 Theos 构建|Theos ビルド開始|Theos 빌드 시작|Запустить сборку Theos|Compilar con Theos
Git Commit|提交 Git 更改|Git コミット|Git 커밋|Создать коммит Git|Crear commit de Git
Fetch HTTPS Docs|获取 HTTPS 文档|HTTPS で文書取得|HTTPS 문서 가져오기|Загрузить документ HTTPS|Obtener documento HTTPS
Web Search|网络搜索|ウェブ検索|웹 검색|Поиск в интернете|Buscar en la web
Run HTTP Request|发送 HTTP 请求|HTTP リクエストを送信|HTTP 요청 실행|Отправить HTTP-запрос|Enviar solicitud HTTP
MCP Tool|MCP 工具|MCP ツール|MCP 도구|Инструмент MCP|Herramienta MCP
Working…|处理中…|作業中…|작업 중…|В работе…|Trabajando…
Stop Process|停止进程|処理を停止|프로세스 중지|Остановить процесс|Detener proceso
Dismiss Process|隐藏进程|処理を非表示|프로세스 숨기기|Скрыть процесс|Ocultar proceso
Execute Plan|执行计划|計画を実行|계획 실행|Выполнить план|Ejecutar plan
Approve|批准|承認|승인|Разрешить|Aprobar
Allow Session|本次会话允许|セッション中は許可|이 세션 동안 허용|Разрешить на сеанс|Permitir durante la sesión
Deny|拒绝|拒否|거부|Запретить|Denegar
Stop Agent Run|停止助手|エージェントを停止|에이전트 중지|Остановить агента|Detener agente
Undo|撤销|元に戻す|실행 취소|Отменить действие|Deshacer
Dismiss Summary|隐藏摘要|概要を非表示|요약 숨기기|Скрыть сводку|Ocultar resumen
Approval required|需要批准|承認が必要です|승인 필요|Нужно подтверждение|Se requiere aprobación
AI running in background…|AI 在后台运行…|AI をバックグラウンドで実行中…|AI 백그라운드 실행 중…|ИИ работает в фоне…|IA activa en segundo plano…
Stop running AI|停止 AI|AI を停止|AI 중지|Остановить ИИ|Detener IA
Unable to display image.|无法显示图片。|画像を表示できません。|이미지를 표시할 수 없습니다.|Не удалось показать изображение.|No se puede mostrar la imagen.
Close Image Preview|关闭图片预览|画像のプレビューを閉じる|이미지 미리보기 닫기|Закрыть просмотр|Cerrar vista previa
Open Code Canvas|打开代码画布|コードキャンバスを開く|코드 캔버스 열기|Открыть холст кода|Abrir lienzo de código
Run Code Snippet|运行代码片段|コード片を実行|코드 조각 실행|Запустить фрагмент|Ejecutar fragmento
Smart Apply to File|智能应用到文件|ファイルに自動適用|파일에 자동 적용|Применить к файлу|Aplicar al archivo
Inserted|已插入|挿入済み|삽입됨|Вставлено|Insertado
Insert|插入|挿入|삽입|Вставить|Insertar
Copied|已复制|コピー済み|복사됨|Скопировано|Copiado
Stop Reading Aloud|停止朗读|読み上げ停止|읽기 중지|Остановить чтение|Detener lectura
Read Response Aloud|朗读回复|回答を読み上げる|답변 읽기|Прочитать ответ|Leer respuesta
Reasoning…|推理中…|推論中…|추론 중…|Анализ…|Razonando…
Thought process|思考过程|思考過程|사고 과정|Ход рассуждения|Razonamiento
Read|读取|読み取り|읽기|Чтение|Lectura
Check|检查|確認|검사|Проверка|Verificación
Analyzing…|分析中…|分析中…|분석 중…|Анализ…|Analizando…
Edit & Resend|编辑并重发|編集して再送|수정 후 재전송|Изменить и отправить|Editar y reenviar
Time-Travel to Here|回到此处|ここまで戻す|여기로 되돌리기|Вернуться сюда|Volver aquí
Fork Thread Here|从此处分支|ここで分岐|여기서 분기|Создать ветку здесь|Crear rama aquí
Accept All|全部接受|すべて承認|모두 수락|Принять всё|Aceptar todo
Reject All|全部拒绝|すべて却下|모두 거절|Отклонить всё|Rechazar todo
Cross-Model|跨模型|別モデル|다른 모델|Другая модель|Otro modelo
Review SSH test|审核 SSH 测试|SSH テストを確認|SSH 테스트 검토|Проверить тест SSH|Revisar prueba SSH
Resolve pending edits before running SSH test|运行 SSH 测试前请处理待定修改|SSH テスト前に未決の編集を確認してください|SSH 테스트 전에 보류 중인 수정을 검토하세요|Сначала разберите ожидающие правки|Resuelve los cambios antes de probar por SSH
Resume Codex Stream|恢复 Codex 输出|Codex 出力を再開|Codex 출력 재개|Продолжить вывод Codex|Reanudar salida de Codex
Regenerate Response|重新生成回复|回答を再生成|답변 다시 생성|Повторить ответ|Regenerar respuesta
Cross-Model Review|跨模型审核|別モデルでレビュー|다른 모델로 검토|Проверить другой моделью|Revisar con otro modelo
More Options|更多选项|その他のオプション|추가 옵션|Другие параметры|Más opciones
Copy Text|复制文本|テキストをコピー|텍스트 복사|Скопировать текст|Copiar texto
Regenerate|重新生成|再生成|다시 생성|Повторить|Regenerar
Approved|已批准|承認済み|승인됨|Одобрено|Aprobado
Rejected|已拒绝|却下済み|거절됨|Отклонено|Rechazado
Accept|接受|承認|수락|Принять|Aceptar
Reject|拒绝|却下|거절|Отклонить|Rechazar
No proposed edits to review.|暂无待审核修改。|確認する変更はありません。|검토할 수정이 없습니다.|Нет предложенных правок.|No hay cambios para revisar.
Hunk Diff Review|逐段审核|差分の確認|변경 단위 검토|Проверка фрагментов|Revisar cambios
Accept All Hunks (All Files)|接受所有文件的更改|全ファイルの差分を承認|모든 파일의 변경 수락|Принять изменения всех файлов|Aceptar cambios de todos los archivos
Reject All Hunks (All Files)|拒绝所有文件的更改|全ファイルの差分を却下|모든 파일의 변경 거절|Отклонить изменения всех файлов|Rechazar cambios de todos los archivos
Reject All Proposals|拒绝所有建议|全提案を却下|모든 제안 거절|Отклонить все предложения|Rechazar todas las propuestas
New|新增|新規|새 항목|Новый|Nuevo
Accept All Hunks|接受所有更改|全差分を承認|모든 변경 수락|Принять все фрагменты|Aceptar todos los cambios
Reject All Hunks|拒绝所有更改|全差分を却下|모든 변경 거절|Отклонить все фрагменты|Rechazar todos los cambios
Accept Hunk|接受此段|差分を承認|변경 수락|Принять фрагмент|Aceptar cambio
Reject Hunk|拒绝此段|差分を却下|변경 거절|Отклонить фрагмент|Rechazar cambio
Checkpointed Apply|应用并创建还原点|復元ポイント付き適用|체크포인트 생성 후 적용|Применить с точкой восстановления|Aplicar con punto de restauración
No line changes|无行更改|行の変更なし|줄 변경 없음|Нет изменённых строк|Sin cambios de líneas
Selected|已选|選択済み|선택됨|Выбрано|Seleccionados
Apply Selected Hunks|应用所选更改|選択した差分を適用|선택한 변경 적용|Применить выбранные изменения|Aplicar los cambios seleccionados
"""
}
