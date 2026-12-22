#!/bin/bash
# Разовая очистка доменов UserDefaults, которые оставили тесты
# (книга улучшений, п. 6.3: «355 доменов com.mycoder.tests.*»).
#
# Тесты теперь берут домены только через фикстуру TestDefaults
# (myCoder/TestSupport/Common/TestDefaults.swift) и удаляют их сами. Этот
# скрипт убирает то, что накопилось раньше. Он ничего не удаляет без
# подтверждения: сначала показывает список, затем спрашивает y/N.
#
# Использование (macOS, не во время прогона тестов):
#   scripts/clean-test-defaults.sh            # домены com.mycoder.tests.*
#   scripts/clean-test-defaults.sh --legacy   # плюс старые имена тестов
#                                             # до фикстуры (<метка>-<UUID>)
#   scripts/clean-test-defaults.sh --list     # только показать, не спрашивать
#
# Удаление — через «defaults delete <домен>», чтобы cfprefsd не вернул
# удалённый plist из своего кэша.
set -euo pipefail

PREFIX="com.mycoder.tests."
PREFS_DIR="${HOME}/Library/Preferences"
UUID_RE='[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}'

# Метки доменов, которые тесты создавали до фикстуры: «<метка>-<UUID>» или
# «<метка>.<UUID>». Собраны из тестов на коммите 2ea2eb6.
LEGACY_LABELS='
    LocalPlannerSettingsTests
    ModelMetadataStoreTests
    ProviderManagementTests
    QuotaPoolTests
    QuotaTests
    RightPanelSpoilerStoreTests
    SidebarExpansionLogicTests
    SidebarTreeBuilderTests
    WebBrowserJournalRemote
    WebBrowserRuntimeTests
    WebRemoteChatStoreTests
    action-access
    action-git
    action-project
    action-session
    action-shot
    add-provider
    api-browser
    api-keys
    ar-dispatch
    attachments
    avatar
    backup-store
    bottom-input
    bottom-panel
    centered-input
    ceo-approval
    ceo-router
    ceo-router-bg
    chat-tab-deleted
    checkout
    checkout-missing
    chromecast
    command-editor
    compaction-banner
    components-batch2
    conn
    console
    content-default
    content-panels
    content-streaming
    content-wizard
    control-menus
    crud-models
    ctx-assembly
    ctx-log
    ctxmode
    custom-card
    custom-providers
    db
    diag-edge
    diagnostics
    disabled
    dropdowns
    empty-chat
    fidx
    gh-flow
    git-guard
    git-panel
    git-runner
    glue
    goal
    goal-dispatch
    goal-panel
    goal-prompt
    goal-row
    goal-verdict
    goals
    guardpaths
    indexing-toggle
    input-fields
    input-menus
    internal-model-tests
    invoke
    key-health
    local-card
    local-extra
    local-providers
    local-row
    lsp-rows
    mcp-rows
    mimo-enablement
    mimo-enablement-local
    mode-draft
    model-params
    model-pickers
    model-spoilers
    models-load
    msg-approval
    msg-cards
    msg-code
    msg-images
    msg-inspector
    msg-markdown
    msg-markdown-blocks
    msg-parts
    msg-raw
    msg-rollback
    msg-rollback-sheet
    msg-row-a
    msg-row-s
    msg-row-u
    msg-usage
    mycoder
    mycoder-cleanslate
    mycoder-provider-enable
    mycoder-retirement
    nav
    navigator
    new-project
    new-project-tab
    no-project-row
    oc-sess-tests
    opencode-ctx
    paste-aware
    pending-card
    plan-question
    probe
    proj
    provider-row
    quota
    remote
    remote-edge
    reset
    reset-tabs
    resolver
    resource-library
    right-panel
    right-panel-collapsed
    right-panel-git
    right-sidebar
    route-journal-tests
    routing
    routing-behavior
    routing-label
    routing-store-tests
    rows-providers
    runner
    rwm
    selection-web
    serve
    session-selection
    sessions
    settings-data
    settings-sidebar
    settings-tabs
    sidebar
    sidebar-action
    sidebar-panel
    sidebar-sheets
    sidebar-spec-bottom
    sidebar-web
    skill-rows
    small-components
    spec-picker
    spec-wizard
    spec-wizard-catalog
    srv
    srv-off
    srv-on
    stat-cards
    status-bar
    steps
    storage-iso
    storage-live
    storage-maint
    switch-candidates
    tabs
    tabs-fix
    term-sub
    test-internal-store
    test-local-legacy
    test-local-providers
    test-local-refresh
    test-local-refresh-fail
    test-local-select
    test-server-catalog
    test\.session-model-restore
    title-bar-tabs
    tolerant-settings
    top-bar
    view-pilot
    view-smoke
    web-card
    web-editors
    web-panel
    web-providers
    web-refresh
    web-section
    web-sections
    web-stop
    webchat-overload
    wipe
    wizard-presentation
    ws-header
'
# Фиксированные имена старых тестов (без UUID).
LEGACY_FIXED='
    test.acp.1
    test.acp.2
    test.acp.3
    test.acp.4
    test.acp.5
    test.acp.6
    claude-vendor-test
    mycoder.model-switch-candidates.tests
'

include_legacy=0
list_only=0
for arg in "$@"; do
    case "$arg" in
        --legacy) include_legacy=1 ;;
        --list) list_only=1 ;;
        -h|--help)
            sed -n '2,17p' "$0"
            exit 0
            ;;
        *)
            echo "Неизвестный аргумент: $arg (см. --help)" >&2
            exit 2
            ;;
    esac
done

if [[ "$(uname)" != "Darwin" ]]; then
    echo "Скрипт для macOS: домены UserDefaults есть только там." >&2
    exit 1
fi

# Все известные домены пользователя: из «defaults domains» и из plist-файлов
# (файл может остаться, даже если cfprefsd его не перечисляет).
all_domains() {
    defaults domains 2>/dev/null | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
    if [[ -d "$PREFS_DIR" ]]; then
        # Keep file names intact and avoid spawning one basename process per plist.
        local file plist_pattern="${PREFIX}*.plist"
        # Only legacy names require scanning every unrelated preference file.
        if [[ $include_legacy -eq 1 ]]; then
            plist_pattern='*.plist'
        fi
        while IFS= read -r -d '' file; do
            file=${file##*/}
            [[ "$file" != *$'\n'* ]] || continue
            printf '%s\n' "${file%.plist}"
        done < <(find "$PREFS_DIR" -maxdepth 1 -name "$plist_pattern" -type f -print0)
    fi
}

# Регулярное выражение для старых имён: метки «как есть», точки экранированы.
legacy_regex() {
    local alternatives
    alternatives=$(echo "$LEGACY_LABELS" | sed -e 's/^[[:space:]]*//' -e '/^$/d' | paste -sd'|' -)
    local fixed
    fixed=$(echo "$LEGACY_FIXED" | sed -e 's/^[[:space:]]*//' -e '/^$/d' -e 's/\./\\./g' | paste -sd'|' -)
    # «mimo-planner-settings-…»: тест писал имя с экранированной
    # интерполяцией, поэтому домен получал буквальный хвост вместо UUID.
    echo "^((${alternatives})[-.]${UUID_RE}|action-state-.+-${UUID_RE}|mimo-planner-settings-.+|${fixed})$"
}

matching_domains() {
    local escaped_prefix="${PREFIX//./\\.}"
    local pattern="^${escaped_prefix}[A-Za-z0-9._-]+$"
    if [[ $include_legacy -eq 1 ]]; then
        pattern="(${pattern})|($(legacy_regex))"
    fi
    all_domains | grep -E "$pattern" | sort -u || true
}

domains=()
while IFS= read -r domain; do
    [[ -n "$domain" ]] && domains+=("$domain")
done < <(matching_domains)

count=${#domains[@]}
if [[ $count -eq 0 ]]; then
    echo "Тестовых доменов UserDefaults не найдено."
    exit 0
fi

echo "Найдено тестовых доменов UserDefaults: $count"
printf '  %s\n' "${domains[@]}"

if [[ $list_only -eq 1 ]]; then
    exit 0
fi
if [[ ! -t 0 ]]; then
    echo "Нет терминала для подтверждения — ничего не удалено." >&2
    exit 1
fi

echo "Не запускайте во время прогона тестов: живые домены тестов тоже попадут в список."
read -r -p "Удалить найденные домены ($count)? [y/N] " answer
case "$answer" in
    y|Y|yes|YES|д|Д|да|ДА) ;;
    *)
        echo "Отменено — ничего не удалено."
        exit 0
        ;;
esac

script_dir="$(cd "$(dirname "$0")" && pwd)"
failed=0
for domain in "${domains[@]}"; do
    if defaults delete "$domain" >/dev/null 2>&1; then
        echo "удалён: $domain"
    elif [[ -f "${PREFS_DIR}/${domain}.plist" ]] &&
         python3 -B "$script_dir/finish_test_defaults.py" --empty-only "$domain"; then
        echo "удалён пустой файл: $domain"
    elif [[ -f "${PREFS_DIR}/${domain}.plist" ]]; then
        echo "не удалось удалить: $domain" >&2
        failed=$((failed + 1))
    else
        echo "уже нет: $domain"
    fi
done

if [[ $failed -gt 0 ]]; then
    echo "Не удалено доменов: $failed" >&2
    exit 1
fi
echo "Готово."
