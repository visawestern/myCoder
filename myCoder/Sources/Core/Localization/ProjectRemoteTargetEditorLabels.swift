/// Metadata-only editor labels in every supported interface language.
/// Fingerprint wording must never imply that a remote peer was contacted,
/// verified or authorized merely because the local record was saved.
package struct ProjectRemoteTargetEditorLabels {
    package let title: String
    package let notice: String
    package let empty: String
    package let add: String
    package let edit: String
    package let revoke: String
    package let first: String
    package let next: String
    package let host: String
    package let login: String
    package let port: String
    package let remoteRoot: String
    package let fingerprint: String
    package let fingerprintHelp: String
    package let save: String
    package let cancel: String
    package let close: String
    package let revokeTitle: String
    package let revokeBody: String
    package let invalidInput: String
    package let stale: String
    package let unavailable: String
    package let recorded: String

    /// - Input: no external text.
    /// - Output: all interface strings for localization completeness tests.
    /// - What: keep every required visible label enumerable.
    /// - Dependencies: static label fields.
    package func all() -> [String] {
        [title, notice, empty, add, edit, revoke, first, next, host, login, port, remoteRoot,
         fingerprint, fingerprintHelp, save, cancel, close, revokeTitle, revokeBody, invalidInput, stale,
         unavailable, recorded]
    }

    /// - Input: explicit selected interface language.
    /// - Output: complete metadata-editor labels without runtime language fallback.
    /// - What: distinguish saved, unverified metadata from a verified host or SSH permission.
    /// - Dependencies: AppLanguage.
    package static func localized(_ language: AppLanguage) -> Self {
        switch language {
        case .english:
            // Kept in helpers to preserve the project's function length limit.
            english
        case .russian: russian
        case .spanish: spanish
        case .french: french
        case .german: german
        case .chineseSimplified: chinese
        case .japanese: japanese
        case .korean: korean
        case .portuguese: portuguese
        case .arabic: arabic
        }
    }

    private static var english: Self {
        .init(title: "Remote servers", notice: "Metadata only. Fingerprints are unverified; no server is contacted and no SSH permission is granted.",
              empty: "No remote servers registered.", add: "Add server", edit: "Edit", revoke: "Remove",
              first: "First page / Refresh", next: "Next page", host: "Host name or IP", login: "Login", port: "Port",
              remoteRoot: "Remote project directory", fingerprint: "Public host-key SHA-256 fingerprint",
              fingerprintHelp: "Paste the expected fingerprint from a trusted source in OpenSSH SHA256:… format, without padding. Saving does not verify it.",
              save: "Save metadata", cancel: "Cancel", close: "Close", revokeTitle: "Remove this registration?",
              revokeBody: "Only this project's saved metadata is removed. The server is not contacted.",
              invalidInput: "Enter a valid host, login, port (1–65535), absolute remote directory and SHA256 fingerprint.",
              stale: "The project or record changed. Close and reopen this editor.",
              unavailable: "Remote server metadata is unavailable. Try again.", recorded: "Unverified")
    }

    private static var russian: Self {
        .init(title: "Удалённые серверы", notice: "Только метаданные. Отпечатки не проверены, подключение к серверам не выполняется и разрешение SSH не выдаётся.",
              empty: "Удалённых серверов пока нет.", add: "Добавить сервер", edit: "Изменить", revoke: "Удалить",
              first: "Первая страница / Обновить", next: "Следующая страница", host: "Имя хоста или IP", login: "Имя пользователя", port: "Порт",
              remoteRoot: "Каталог проекта на сервере", fingerprint: "Отпечаток SHA-256 публичного ключа хоста",
              fingerprintHelp: "Вставьте ожидаемый отпечаток из доверенного источника в формате OpenSSH SHA256:… без дополнения. Сохранение его не проверяет.",
              save: "Сохранить метаданные", cancel: "Отмена", close: "Закрыть", revokeTitle: "Удалить эту запись?",
              revokeBody: "Удаляются только сохранённые метаданные этого проекта. Подключения к серверу не будет.",
              invalidInput: "Укажите допустимые хост, имя пользователя, порт (1–65535), абсолютный удалённый каталог и отпечаток SHA256.",
              stale: "Проект или запись изменились. Закройте и снова откройте редактор.",
              unavailable: "Метаданные удалённых серверов недоступны. Повторите попытку.", recorded: "Не проверен")
    }

    private static var spanish: Self {
        .init(title: "Servidores remotos", notice: "Solo metadatos. Las huellas no se han verificado; no se contacta con ningún servidor ni se concede permiso SSH.",
              empty: "No hay servidores remotos registrados.", add: "Añadir servidor", edit: "Editar", revoke: "Quitar",
              first: "Primera página / Actualizar", next: "Página siguiente", host: "Nombre de host o IP", login: "Usuario", port: "Puerto",
              remoteRoot: "Directorio remoto del proyecto", fingerprint: "Huella SHA-256 de la clave pública del host",
              fingerprintHelp: "Pegue la huella esperada de una fuente de confianza en formato OpenSSH SHA256:…, sin relleno. Guardarla no la verifica.",
              save: "Guardar metadatos", cancel: "Cancelar", close: "Cerrar", revokeTitle: "¿Quitar este registro?",
              revokeBody: "Solo se quitan los metadatos guardados de este proyecto. No se contacta con el servidor.",
              invalidInput: "Introduzca un host, usuario, puerto (1–65535), directorio remoto absoluto y huella SHA256 válidos.",
              stale: "El proyecto o el registro ha cambiado. Cierre y vuelva a abrir el editor.",
              unavailable: "Los metadatos del servidor remoto no están disponibles. Inténtelo de nuevo.", recorded: "Sin verificar")
    }

    private static var french: Self {
        .init(title: "Serveurs distants", notice: "Métadonnées uniquement. Les empreintes ne sont pas vérifiées ; aucun serveur n’est contacté et aucun accès SSH n’est autorisé.",
              empty: "Aucun serveur distant enregistré.", add: "Ajouter un serveur", edit: "Modifier", revoke: "Retirer",
              first: "Première page / Actualiser", next: "Page suivante", host: "Nom d’hôte ou IP", login: "Identifiant", port: "Port",
              remoteRoot: "Répertoire distant du projet", fingerprint: "Empreinte SHA-256 de la clé publique de l’hôte",
              fingerprintHelp: "Collez l’empreinte attendue provenant d’une source fiable, au format OpenSSH SHA256:… sans remplissage. L’enregistrer ne la vérifie pas.",
              save: "Enregistrer les métadonnées", cancel: "Annuler", close: "Fermer", revokeTitle: "Retirer cet enregistrement ?",
              revokeBody: "Seules les métadonnées enregistrées de ce projet sont retirées. Le serveur n’est pas contacté.",
              invalidInput: "Saisissez un hôte, un identifiant, un port (1–65535), un répertoire distant absolu et une empreinte SHA256 valides.",
              stale: "Le projet ou l’enregistrement a changé. Fermez puis rouvrez l’éditeur.",
              unavailable: "Les métadonnées du serveur distant ne sont pas accessibles. Réessayez.", recorded: "Non vérifié")
    }

    private static var german: Self {
        .init(title: "Remote-Server", notice: "Nur Metadaten. Fingerabdrücke sind nicht geprüft; es wird kein Server kontaktiert und keine SSH-Berechtigung erteilt.",
              empty: "Keine Remote-Server registriert.", add: "Server hinzufügen", edit: "Bearbeiten", revoke: "Entfernen",
              first: "Erste Seite / Aktualisieren", next: "Nächste Seite", host: "Hostname oder IP", login: "Anmeldename", port: "Port",
              remoteRoot: "Entferntes Projektverzeichnis", fingerprint: "SHA-256-Fingerabdruck des öffentlichen Hostschlüssels",
              fingerprintHelp: "Fügen Sie den erwarteten Fingerabdruck aus einer vertrauenswürdigen Quelle im OpenSSH-Format SHA256:… ohne Auffüllzeichen ein. Speichern prüft ihn nicht.",
              save: "Metadaten speichern", cancel: "Abbrechen", close: "Schließen", revokeTitle: "Diesen Eintrag entfernen?",
              revokeBody: "Nur die gespeicherten Metadaten dieses Projekts werden entfernt. Der Server wird nicht kontaktiert.",
              invalidInput: "Geben Sie gültigen Host, Anmeldenamen, Port (1–65535), absolutes Remote-Verzeichnis und SHA256-Fingerabdruck ein.",
              stale: "Das Projekt oder der Eintrag hat sich geändert. Öffnen Sie den Editor erneut.",
              unavailable: "Remote-Server-Metadaten sind nicht verfügbar. Versuchen Sie es erneut.", recorded: "Nicht geprüft")
    }

    private static var chinese: Self {
        .init(title: "远程服务器", notice: "仅保存元数据。指纹未经验证；不会联系服务器，也不会授予 SSH 权限。",
              empty: "尚未登记远程服务器。", add: "添加服务器", edit: "编辑", revoke: "移除",
              first: "第一页 / 刷新", next: "下一页", host: "主机名或 IP 地址", login: "登录名", port: "端口",
              remoteRoot: "远程项目目录", fingerprint: "主机公钥 SHA-256 指纹",
              fingerprintHelp: "粘贴来自可信来源的预期指纹，格式为 OpenSSH SHA256:…，不带填充字符。保存不代表验证。",
              save: "保存元数据", cancel: "取消", close: "关闭", revokeTitle: "移除此登记？",
              revokeBody: "仅移除此项目保存的元数据，不会联系服务器。",
              invalidInput: "请输入有效的主机、登录名、端口（1–65535）、绝对远程目录和 SHA256 指纹。",
              stale: "项目或记录已更改。请关闭并重新打开编辑器。",
              unavailable: "远程服务器元数据不可用。请重试。", recorded: "未经验证")
    }

    private static var japanese: Self {
        .init(title: "リモートサーバー", notice: "メタデータのみ。フィンガープリントは未確認です。サーバーへの接続や SSH 権限の付与は行いません。",
              empty: "リモートサーバーは登録されていません。", add: "サーバーを追加", edit: "編集", revoke: "削除",
              first: "最初のページ / 更新", next: "次のページ", host: "ホスト名または IP", login: "ログイン名", port: "ポート",
              remoteRoot: "リモートプロジェクトディレクトリ", fingerprint: "ホスト公開鍵の SHA-256 フィンガープリント",
              fingerprintHelp: "信頼できる情報源から取得した想定フィンガープリントを、パディングなしの OpenSSH SHA256:… 形式で貼り付けてください。保存は検証ではありません。",
              save: "メタデータを保存", cancel: "キャンセル", close: "閉じる", revokeTitle: "この登録を削除しますか？",
              revokeBody: "このプロジェクトの保存済みメタデータのみ削除します。サーバーには接続しません。",
              invalidInput: "有効なホスト、ログイン名、ポート（1–65535）、絶対リモートディレクトリ、SHA256 フィンガープリントを入力してください。",
              stale: "プロジェクトまたは記録が変更されました。エディターを閉じて開き直してください。",
              unavailable: "リモートサーバーのメタデータを利用できません。再試行してください。", recorded: "未確認")
    }

    private static var korean: Self {
        .init(title: "원격 서버", notice: "메타데이터만 저장합니다. 지문은 검증되지 않았으며 서버에 연결하거나 SSH 권한을 부여하지 않습니다.",
              empty: "등록된 원격 서버가 없습니다.", add: "서버 추가", edit: "편집", revoke: "제거",
              first: "첫 페이지 / 새로 고침", next: "다음 페이지", host: "호스트 이름 또는 IP", login: "로그인 이름", port: "포트",
              remoteRoot: "원격 프로젝트 디렉터리", fingerprint: "호스트 공개 키 SHA-256 지문",
              fingerprintHelp: "신뢰할 수 있는 출처의 예상 지문을 패딩 없는 OpenSSH SHA256:… 형식으로 붙여 넣으세요. 저장해도 검증되지는 않습니다.",
              save: "메타데이터 저장", cancel: "취소", close: "닫기", revokeTitle: "이 등록을 제거할까요?",
              revokeBody: "이 프로젝트에 저장된 메타데이터만 제거합니다. 서버에는 연결하지 않습니다.",
              invalidInput: "유효한 호스트, 로그인 이름, 포트(1–65535), 절대 원격 디렉터리 및 SHA256 지문을 입력하세요.",
              stale: "프로젝트 또는 기록이 변경되었습니다. 편집기를 닫고 다시 여세요.",
              unavailable: "원격 서버 메타데이터를 사용할 수 없습니다. 다시 시도하세요.", recorded: "미검증")
    }

    private static var portuguese: Self {
        .init(title: "Servidores remotos", notice: "Apenas metadados. As impressões digitais não foram verificadas; nenhum servidor é contactado e nenhuma permissão SSH é concedida.",
              empty: "Nenhum servidor remoto registado.", add: "Adicionar servidor", edit: "Editar", revoke: "Remover",
              first: "Primeira página / Atualizar", next: "Página seguinte", host: "Nome do host ou IP", login: "Utilizador", port: "Porta",
              remoteRoot: "Diretório remoto do projeto", fingerprint: "Impressão digital SHA-256 da chave pública do host",
              fingerprintHelp: "Cole a impressão digital esperada de uma fonte de confiança no formato OpenSSH SHA256:…, sem preenchimento. Guardar não a verifica.",
              save: "Guardar metadados", cancel: "Cancelar", close: "Fechar", revokeTitle: "Remover este registo?",
              revokeBody: "Só os metadados guardados deste projeto são removidos. O servidor não é contactado.",
              invalidInput: "Introduza host, utilizador, porta (1–65535), diretório remoto absoluto e impressão digital SHA256 válidos.",
              stale: "O projeto ou registo mudou. Feche e volte a abrir o editor.",
              unavailable: "Os metadados do servidor remoto estão indisponíveis. Tente novamente.", recorded: "Não verificado")
    }

    private static var arabic: Self {
        .init(title: "الخوادم البعيدة", notice: "بيانات وصفية فقط. لم تُتحقق البصمات؛ لا يتم الاتصال بأي خادم ولا منح إذن SSH.",
              empty: "لا توجد خوادم بعيدة مسجلة.", add: "إضافة خادم", edit: "تعديل", revoke: "إزالة",
              first: "الصفحة الأولى / تحديث", next: "الصفحة التالية", host: "اسم المضيف أو عنوان IP", login: "اسم تسجيل الدخول", port: "المنفذ",
              remoteRoot: "دليل المشروع البعيد", fingerprint: "بصمة SHA-256 لمفتاح المضيف العام",
              fingerprintHelp: "ألصق البصمة المتوقعة من مصدر موثوق بتنسيق OpenSSH SHA256:… دون حشو. لا يؤدي حفظها إلى التحقق منها.",
              save: "حفظ البيانات الوصفية", cancel: "إلغاء", close: "إغلاق", revokeTitle: "إزالة هذا التسجيل؟",
              revokeBody: "تُزال فقط البيانات الوصفية المحفوظة لهذا المشروع. لا يتم الاتصال بالخادم.",
              invalidInput: "أدخل مضيفًا واسم تسجيل دخول ومنفذًا (1–65535) ودليلًا بعيدًا مطلقًا وبصمة SHA256 صالحة.",
              stale: "تغير المشروع أو السجل. أغلق المحرر وافتحه مجددًا.",
              unavailable: "البيانات الوصفية للخادم البعيد غير متاحة. حاول مجددًا.", recorded: "غير متحقق")
    }
}
