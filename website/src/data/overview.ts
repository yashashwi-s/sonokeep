import { say, sayFixed, type FaqEntry, type LocaleCode } from "@/lib/seo";

// The one-page overview in each language. Terms follow the app's own
// translations (Localizable.xcstrings) and the App Store texts.
export interface Overview {
  title: string;
  description: string;
  skip: string;
  dark: string;
  heading: [string, string];
  lead: string;
  download: string;
  get: string;
  languageNote: string;
  screenshot: string;
  features: { heading: [string, string]; intro: string; items: [string, string][] };
  formats: string;
  mobile: { heading: [string, string]; text: string; ipad: string; iphone: string };
  faq: { heading: [string, string]; items: FaqEntry[] };
  closing: { heading: [string, string]; text: string; requirements: string };
  english: string;
  links: { features: string; compare: string; guides: string; faq: string; support: string; privacy: string; source: string };
  footer: string;
  builtBy: string;
}

const FORMATS = "FLAC, ALAC, MP3, AAC, WAV, AIFF, DSF, DFF, Ogg Vorbis, Opus, WavPack, APE";

export const OVERVIEWS: Record<LocaleCode, (launch: string) => Overview> = {
  de: launch => ({
    title: "SonoKeep: Musik-Player für Mac, iPhone und iPad",
    description: "Kostenloser Musik-Player für deine eigenen Dateien: FLAC, MP3 und Hi-Res offline auf dem Mac hören, Tags bearbeiten und die alte Mediathek mitnehmen. Ohne Konto.",
    skip: "Zum Inhalt springen",
    dark: "Dunkles Erscheinungsbild",
    heading: ["Deine Musik", "bleibt deine"],
    lead: `Gerippte CDs, gekaufte Alben, alte MP3s: SonoKeep macht daraus eine Mediathek auf deinem Mac und spielt sie offline ab. ${say(`Kostenlos. iPhone und iPad folgen am ${launch}.`, "Kostenlos, auch für iPhone und iPad.")}`,
    download: "Im Mac App Store laden",
    get: "SonoKeep laden",
    languageNote: `${say(`Die Version im App Store ist noch auf Englisch. Auf Deutsch kommt SonoKeep am ${launch} mit Version 1.1.`, "SonoKeep gibt es auf Deutsch, für Mac, iPhone und iPad.")}`,
    screenshot: "SonoKeep auf dem Mac: Alben mit Covern, daneben die Details zum Album",
    features: {
      heading: ["Für Musik,", "die dir gehört"],
      intro: "SonoKeep liest deine Ordner dort, wo sie sind. Es ändert nichts an den Dateien, solange du es nicht willst.",
      items: [
        ["Nimm deine alte Mediathek mit", "SonoKeep übernimmt Playlists, Bewertungen und Wiedergaben aus Apple Music, MusicBee, foobar2000 und Swinsian. Eine Vorschau zeigt dir vorher, was sich ändert."],
        ["Alles wiederfinden", "Suche nach Titel, Album, Künstler oder Genre, schon beim Tippen. Stöbere nach Covern oder im Spaltenbrowser. Klassik hat eine eigene Ansicht nach Komponist, Werk und Satz."],
        ["Richtig gut hören", "Alben laufen ohne Lücken. Einen Equalizer gibt es auch. Mit einem USB-DAC spielt SonoKeep jeden Titel in seiner eigenen Abtastrate, auf Wunsch im Exklusivmodus."],
        ["Ordnung halten", "Korrigiere Tags und Cover, einzeln oder viele auf einmal. Geänderte Tags bleiben in SonoKeep, bis du „Sicheres Tag-Schreiben“ einschaltest. Dann legt die App vorher eine Sicherung an."],
        ["Echt verlustfrei?", "Am Spektrogramm erkennst du oft, ob eine „verlustfreie“ Datei in Wahrheit aus einer MP3 stammt. Die Duplikatsuche hilft dir, die bessere Kopie zu behalten."],
        ["Für unterwegs", "Kopiere Playlists oder die ganze Mediathek auf eine SD-Karte, einen USB-Stick, einen tragbaren Player oder einen iPod mit Rockbox."],
      ],
    },
    formats: "12 Formate auf dem Mac",
    mobile: {
      heading: say(["Bald auch", "unterwegs"], ["Auch", "unterwegs"]),
      text: `${say(`Am ${launch} kommt SonoKeep für iPhone und iPad. Musik`, "SonoKeep gibt es auch für iPhone und iPad. Musik")}, Playlists, Bewertungen und Wiedergaben gleichst du über dein eigenes WLAN mit dem Mac ab, ohne Cloud und ohne Konto.`,
      ipad: "SonoKeep auf dem iPad: Songtext neben dem Cover",
      iphone: "SonoKeep auf dem iPhone: der laufende Titel",
    },
    faq: {
      heading: ["Kurz", "gefragt"],
      items: [
        { question: "Was kostet SonoKeep?", answer: "Die App ist kostenlos, ohne Konto, ohne Werbung und ohne Abo. Der Quellcode ist öffentlich." },
        { question: "Kann ich FLAC auf dem Mac abspielen, ohne umzuwandeln?", answer: `Ja. Die Musik-App von Apple nimmt keine FLAC-Dateien an, SonoKeep schon. Diese Formate spielt es: ${FORMATS}.` },
        { question: "Verändert SonoKeep meine Dateien?", answer: "Nein, nicht von sich aus. Deine Dateien bleiben in ihren Ordnern. Korrigierte Tags speichert SonoKeep zuerst nur in der eigenen Mediathek. Erst wenn du „Sicheres Tag-Schreiben“ einschaltest, schreibt es in die Dateien und sichert vorher die alten Tags." },
        { question: "Auf welchen Macs läuft es?", answer: "Auf Macs mit macOS 14 Sonoma oder neuer, mit Apple-Chip oder Intel-Prozessor." + sayFixed(" Unter macOS 14 und 15 brauchst du Version 1.0.1. Zeigt der App Store noch 1.0.0, wartet das Update auf die Prüfung durch Apple.", "") },
        { question: "Gibt es SonoKeep auf Deutsch?", answer: `${say(`Ja, ab dem ${launch}. Version 1.1 kommt auf Deutsch, Englisch, Spanisch, Französisch, Japanisch, Koreanisch und in vereinfachtem Chinesisch. Die heutige Mac-Version 1.0 ist auf Englisch.`, "Ja, seit Version 1.1. Es gibt SonoKeep auf Deutsch, Englisch, Spanisch, Französisch, Japanisch, Koreanisch und in vereinfachtem Chinesisch.")}` },
      ],
    },
    closing: {
      heading: ["Hol dir SonoKeep.", "Kostenlos."],
      text: `${say(`Für den Mac gibt es SonoKeep jetzt im Mac App Store. iPhone und iPad folgen am ${launch}.`, "SonoKeep gibt es im App Store, für Mac, iPhone und iPad.")}`,
      requirements: "macOS 14 Sonoma oder neuer (Apple-Chip und Intel) · iOS und iPadOS ab 17.0 · Open Source · Ohne Konto und Abo",
    },
    english: "Mehr dazu auf Englisch",
    links: { features: "Funktionen", compare: "17 Player im Vergleich", guides: "Anleitungen", faq: "Fragen und Antworten", support: "Hilfe", privacy: "Datenschutz", source: "Quellcode auf GitHub" },
    footer: "Fußzeile",
    builtBy: "Entwickelt von",
  }),

  es: launch => ({
    title: "SonoKeep: reproductor de música para Mac, iPhone y iPad",
    description: "Reproductor gratis para la música que es tuya. Escucha FLAC, MP3 y Hi-Res sin conexión en el Mac, corrige etiquetas y trae tu biblioteca de siempre. Sin cuenta.",
    skip: "Saltar al contenido",
    dark: "Aspecto oscuro",
    heading: ["Tu música", "sigue siendo tuya"],
    lead: `CD que copiaste, álbumes que compraste, MP3 de hace años: SonoKeep los reúne en una biblioteca en tu Mac y los reproduce sin conexión. ${say(`Es gratis. Las versiones para iPhone y iPad llegan el ${launch}.`, "Es gratis, también en el iPhone y el iPad.")}`,
    download: "Descargar en el Mac App Store",
    get: "Descargar SonoKeep",
    languageNote: `${say(`La versión que hay hoy en el App Store está en inglés. En español llega el ${launch}, con la versión 1.1.`, "SonoKeep está en español, para Mac, iPhone y iPad.")}`,
    screenshot: "SonoKeep en el Mac: álbumes con sus carátulas y, al lado, los datos del álbum",
    features: {
      heading: ["Para la música", "que es tuya"],
      intro: "SonoKeep lee tus carpetas donde están. No cambia nada en los archivos si tú no se lo pides.",
      items: [
        ["Trae tu biblioteca de siempre", "Las listas de reproducción, las valoraciones y las reproducciones llegan desde Apple Music, MusicBee, foobar2000 y Swinsian. Antes de aceptar, una vista previa te enseña qué va a cambiar."],
        ["Encuéntralo todo", "Busca canciones, álbumes, artistas o géneros mientras escribes. Explora por carátulas o con el Explorador de columnas. La música clásica tiene su propia vista, por compositor, obra y movimiento."],
        ["Escúchala como es debido", "Los discos suenan sin cortes entre canciones. También hay ecualizador. Con un DAC USB, cada canción sale a su propia frecuencia de muestreo y, si quieres, en modo exclusivo."],
        ["Mantenla en orden", "Corrige etiquetas y carátulas, de una en una o muchas a la vez. Los cambios en las etiquetas se quedan en SonoKeep hasta que actives la Escritura segura de etiquetas, que antes guarda una copia de las originales."],
        ["¿Sin pérdida de verdad?", "El espectrograma te ayuda a ver si un archivo «sin pérdida» salió en realidad de un MP3. El Buscador de duplicados te ayuda a quedarte con la mejor copia."],
        ["Llévala contigo", "Copia tus listas o toda la biblioteca a una tarjeta SD, una memoria USB, un reproductor portátil o un iPod con Rockbox."],
      ],
    },
    formats: "12 formatos en el Mac",
    mobile: {
      heading: ["Pronto,", "también fuera de casa"],
      text: `${say(`El ${launch} llega SonoKeep para iPhone y iPad. La música`, "SonoKeep también está en el iPhone y el iPad. La música")}, las listas, las valoraciones y las reproducciones se sincronizan con el Mac por tu propia red Wi-Fi, sin nube y sin cuenta.`,
      ipad: "SonoKeep en el iPad: la letra junto a la carátula",
      iphone: "SonoKeep en el iPhone: la canción que está sonando",
    },
    faq: {
      heading: ["Preguntas", "rápidas"],
      items: [
        { question: "¿Cuánto cuesta SonoKeep?", answer: "La app es gratis, sin cuenta, sin anuncios y sin suscripción. El código fuente es público." },
        { question: "¿Puedo reproducir FLAC en el Mac sin convertirlo?", answer: `Sí. La app Música de Apple no acepta archivos FLAC, pero SonoKeep sí. Reproduce estos formatos: ${FORMATS}.` },
        { question: "¿SonoKeep modifica mis archivos?", answer: "Por su cuenta, no. Tus archivos se quedan en sus carpetas. Las etiquetas que corrijas se guardan primero solo en la biblioteca de SonoKeep. Si activas la Escritura segura de etiquetas, las escribe en los archivos y antes guarda una copia de las anteriores." },
        { question: "¿En qué Mac funciona?", answer: "En los Mac con macOS 14 Sonoma o posterior, con chip de Apple o procesador Intel." + sayFixed(" En macOS 14 y 15 necesitas la versión 1.0.1. Si el App Store todavía muestra la 1.0.0, la actualización está pendiente de la revisión de Apple.", "") },
        { question: "¿Está SonoKeep en español?", answer: `${say(`Sí, a partir del ${launch}. La versión 1.1 llega en español, inglés, alemán, francés, japonés, coreano y chino simplificado. La versión 1.0 para Mac que hay hoy está en inglés.`, "Sí, desde la versión 1.1. Está en español, inglés, alemán, francés, japonés, coreano y chino simplificado.")}` },
      ],
    },
    closing: {
      heading: ["SonoKeep.", "Gratis."],
      text: `${say(`SonoKeep para Mac ya está en el Mac App Store. Las versiones para iPhone y iPad llegan el ${launch}.`, "SonoKeep está en el App Store, para Mac, iPhone y iPad.")}`,
      requirements: "macOS 14 Sonoma o posterior (chip de Apple e Intel) · iOS y iPadOS 17.0 o posterior · Código abierto · Sin cuenta ni suscripción",
    },
    english: "Más información, en inglés",
    links: { features: "Funciones", compare: "17 reproductores comparados", guides: "Guías", faq: "Preguntas frecuentes", support: "Ayuda", privacy: "Privacidad", source: "Código en GitHub" },
    footer: "Pie de página",
    builtBy: "Creado por",
  }),

  fr: launch => ({
    title: "SonoKeep : lecteur de musique pour Mac, iPhone et iPad",
    description: "Lecteur gratuit pour la musique que vous possédez. Écoutez FLAC, MP3 et Hi-Res hors ligne sur Mac, corrigez les tags et reprenez votre ancienne bibliothèque.",
    skip: "Aller au contenu",
    dark: "Apparence sombre",
    heading: ["Votre musique", "reste la vôtre"],
    lead: `CD importés, albums achetés, vieux MP3 : SonoKeep les réunit dans une bibliothèque sur votre Mac et les lit hors ligne. ${say(`C’est gratuit. Les versions iPhone et iPad arrivent le ${launch}.`, "C’est gratuit, aussi sur iPhone et iPad.")}`,
    download: "Télécharger sur le Mac App Store",
    get: "Obtenir SonoKeep",
    languageNote: `${say(`La version disponible aujourd’hui sur l’App Store est en anglais. SonoKeep arrive en français le ${launch}, avec la version 1.1.`, "SonoKeep est en français, sur Mac, iPhone et iPad.")}`,
    screenshot: "SonoKeep sur Mac : les albums avec leurs pochettes et, à côté, les détails de l’album",
    features: {
      heading: ["Pour la musique", "que vous possédez"],
      intro: "SonoKeep lit vos dossiers là où ils sont. Il ne change rien dans les fichiers sans votre accord.",
      items: [
        ["Reprenez votre ancienne bibliothèque", "SonoKeep reprend vos listes de lecture, notes et nombres d’écoutes depuis Apple Music, MusicBee, foobar2000 et Swinsian. Un aperçu vous montre d’abord ce qui va changer."],
        ["Tout retrouver", "Morceaux, albums, artistes et genres apparaissent au fil de la frappe. Parcourez votre musique par pochettes ou avec le Navigateur par colonnes. Le classique a sa propre vue, par compositeur, œuvre et mouvement."],
        ["Écouter comme il faut", "Les albums s’enchaînent sans blanc. Il y a aussi un égaliseur. Avec un DAC USB, chaque morceau est lu à sa propre fréquence d’échantillonnage, en mode exclusif si vous le souhaitez."],
        ["Mettre de l’ordre", "Corrigez tags et pochettes, un par un ou par lots. Les tags modifiés restent dans SonoKeep tant que vous n’activez pas l’Écriture sécurisée des tags, qui fait d’abord une sauvegarde."],
        ["Vraiment sans perte ?", "Le spectrogramme vous aide à voir si un fichier « sans perte » vient en réalité d’un MP3. La Recherche de doublons vous aide à garder la meilleure copie."],
        ["Emporter sa musique", "Copiez vos listes de lecture ou toute la bibliothèque sur une carte SD, une clé USB, un baladeur ou un iPod sous Rockbox."],
      ],
    },
    formats: "12 formats sur Mac",
    mobile: {
      heading: ["Bientôt", "dans votre poche"],
      text: `${say(`SonoKeep pour iPhone et iPad arrive le ${launch}. Musique`, "SonoKeep existe aussi pour iPhone et iPad. Musique")}, listes de lecture, notes et nombres d’écoutes se synchronisent avec le Mac via votre propre réseau Wi-Fi, sans cloud ni compte.`,
      ipad: "SonoKeep sur iPad : les paroles à côté de la pochette",
      iphone: "SonoKeep sur iPhone : le morceau en cours",
    },
    faq: {
      heading: ["Questions", "rapides"],
      items: [
        { question: "Combien coûte SonoKeep ?", answer: "L’app est gratuite, sans compte, sans publicité et sans abonnement. Le code source est public." },
        { question: "Puis-je lire des FLAC sur Mac sans les convertir ?", answer: `Oui. L’app Musique d’Apple n’accepte pas les fichiers FLAC, SonoKeep si. Il lit ces formats : ${FORMATS}.` },
        { question: "SonoKeep modifie-t-il mes fichiers ?", answer: "Pas de lui-même. Vos fichiers restent dans leurs dossiers. Les tags que vous corrigez sont d’abord enregistrés dans la bibliothèque de SonoKeep uniquement. Si vous activez l’Écriture sécurisée des tags, il les écrit dans les fichiers après avoir sauvegardé les anciens." },
        { question: "Sur quels Mac fonctionne-t-il ?", answer: "Sur les Mac avec macOS 14 Sonoma ou version ultérieure, à puce Apple ou processeur Intel." + sayFixed(" Sous macOS 14 et 15, il vous faut la version 1.0.1. Si l’App Store affiche encore la 1.0.0, la mise à jour attend la validation d’Apple.", "") },
        { question: "SonoKeep existe-t-il en français ?", answer: `${say(`Oui, à partir du ${launch}. La version 1.1 arrive en français, anglais, allemand, espagnol, japonais, coréen et chinois simplifié. La version 1.0 pour Mac disponible aujourd’hui est en anglais.`, "Oui, depuis la version 1.1. Il est en français, anglais, allemand, espagnol, japonais, coréen et chinois simplifié.")}` },
      ],
    },
    closing: {
      heading: ["SonoKeep.", "Gratuit."],
      text: `${say(`SonoKeep pour Mac est déjà sur le Mac App Store. Les versions iPhone et iPad arrivent le ${launch}.`, "SonoKeep est sur l’App Store, pour Mac, iPhone et iPad.")}`,
      requirements: "macOS 14 Sonoma ou ultérieur (puce Apple et Intel) · iOS et iPadOS 17.0 ou ultérieur · Open source · Sans compte ni abonnement",
    },
    english: "En savoir plus, en anglais",
    links: { features: "Fonctionnalités", compare: "17 lecteurs comparés", guides: "Guides", faq: "Questions fréquentes", support: "Aide", privacy: "Confidentialité", source: "Code source sur GitHub" },
    footer: "Pied de page",
    builtBy: "Créé par",
  }),

  ja: launch => ({
    title: "SonoKeep: Mac・iPhone・iPadの音楽プレーヤー",
    description: "手持ちの音楽ファイルのための無料プレーヤー。FLAC、MP3、ハイレゾをMacでオフライン再生し、タグの編集や、これまでのライブラリの引き継ぎもできます。アカウントは不要です。",
    skip: "本文へ移動",
    dark: "ダークモード",
    heading: ["あなたの音楽は", "あなたのもの"],
    lead: `CDから取り込んだアルバム、購入した曲、昔のMP3。SonoKeepは、そのすべてをMac上の一つのライブラリにまとめ、オフラインで再生します。${say(`アプリは無料です。iPhone版とiPad版は${launch}に登場します。`, "iPhone版とiPad版もあり、すべて無料です。")}`,
    download: "Mac App Storeでダウンロード",
    get: "SonoKeepを入手",
    languageNote: `${say(`現在App Storeにあるバージョンは英語です。日本語には、${launch}公開のバージョン1.1で対応します。`, "Mac、iPhone、iPadのどれでも、日本語で使えます。")}`,
    screenshot: "MacのSonoKeep。アルバムのアートワークが並び、横にアルバムの詳細が表示されている画面",
    features: {
      heading: ["手元にある", "音楽のために"],
      intro: "SonoKeepは、フォルダを今の場所のまま読み込みます。勝手にファイルの中身を書き換えることはありません。",
      items: [
        ["これまでのライブラリを引き継ぐ", "Apple Music、MusicBee、foobar2000、Swinsianから、プレイリスト、評価、再生回数を取り込めます。変更の内容は、取り込む前に確かめられます。"],
        ["すぐに見つかる", "曲、アルバム、アーティスト、ジャンルを、入力しながら検索。アートワークやカラムブラウザでも探せます。クラシックには、作曲家、作品、楽章でたどれる専用の表示があります。"],
        ["きちんと聴く", "ライブ盤も交響曲も、曲間が途切れません。イコライザもあります。USB DACには、曲ごとのサンプルレートのまま送れます。排他モードにも対応しています。"],
        ["整理する", "タグとアートワークを1曲ずつ、またはまとめて直せます。「安全なタグ書き込み」をオンにするまで、タグの編集はSonoKeepの中だけに保存されます。オンにすると、書き込む前にバックアップを取ります。"],
        ["本当にロスレスか調べる", "「ロスレス」のファイルが、実はMP3から作られたものではないかを、スペクトログラムで調べられます。重複ファインダーで、良いほうを残せます。"],
        ["持ち出す", "プレイリストやライブラリ全体を、SDカード、USBメモリ、携帯プレーヤー、Rockboxを入れたiPodにコピーできます。"],
      ],
    },
    formats: "Macで再生できる12の形式",
    mobile: {
      heading: ["もうすぐ、", "外でも"],
      text: `${say(`iPhone版とiPad版は${launch}に登場します。音楽`, "iPhoneとiPadでも使えます。音楽")}、プレイリスト、評価、再生回数を、自宅のWi-FiでMacと同期。クラウドもアカウントも使いません。`,
      ipad: "iPadのSonoKeep。アートワークの横に歌詞が表示されている画面",
      iphone: "iPhoneのSonoKeep。再生中の曲の画面",
    },
    faq: {
      heading: ["よくある", "質問"],
      items: [
        { question: "SonoKeepはいくらですか？", answer: "アプリは無料です。アカウントも広告もサブスクリプションもありません。ソースコードは公開されています。" },
        { question: "FLACを変換せずにMacで再生できますか？", answer: `はい。Appleの「ミュージック」アプリはFLACファイルを読み込めませんが、SonoKeepなら再生できます。対応形式は、${FORMATS}です。` },
        { question: "音楽ファイルは変更されますか？", answer: "勝手に変更することはありません。ファイルは元のフォルダに置いたままです。直したタグは、まずSonoKeepのライブラリだけに保存されます。「安全なタグ書き込み」をオンにすると、元のタグをバックアップしてからファイルに書き込みます。" },
        { question: "どのMacで使えますか？", answer: "macOS 14 Sonoma以降のMacで使えます。AppleシリコンとIntelの両方に対応しています。" + sayFixed("macOS 14と15では、バージョン1.0.1が必要です。App Storeの表示がまだ1.0.0の場合、アップデートはAppleの審査待ちです。", "") },
        { question: "日本語で使えますか？", answer: `${say(`${launch}から使えます。バージョン1.1は、日本語、英語、ドイツ語、スペイン語、フランス語、韓国語、簡体字中国語に対応します。現在のMac版1.0は英語です。`, "はい、バージョン1.1から使えます。日本語、英語、ドイツ語、スペイン語、フランス語、韓国語、簡体字中国語に対応しています。")}` },
      ],
    },
    closing: {
      heading: ["SonoKeepを", "無料で"],
      text: `${say(`Mac版は、Mac App Storeで公開中です。iPhone版とiPad版は${launch}に登場します。`, "Mac版、iPhone版、iPad版をApp Storeで公開中です。")}`,
      requirements: "macOS 14 Sonoma以降（AppleシリコンとIntel）· iOS・iPadOS 17.0以降 · オープンソース · アカウント、サブスクリプション不要",
    },
    english: "詳しい情報（英語）",
    links: { features: "機能", compare: "17のプレーヤーを比較", guides: "ガイド", faq: "よくある質問", support: "サポート", privacy: "プライバシー", source: "GitHubのソースコード" },
    footer: "フッター",
    builtBy: "開発：",
  }),

  ko: launch => ({
    title: "SonoKeep: Mac, iPhone, iPad용 음악 플레이어",
    description: "직접 소장한 음악 파일을 위한 무료 플레이어입니다. Mac에서 FLAC, MP3, 고음질 음원을 오프라인으로 듣고, 태그를 고치고, 쓰던 라이브러리를 그대로 가져오세요.",
    skip: "본문으로 이동",
    dark: "다크 모드",
    heading: ["내 음악은", "내 것"],
    lead: `CD에서 추출한 앨범, 구입한 곡, 오래된 MP3. SonoKeep은 그 음악을 Mac의 라이브러리 하나로 모아 오프라인으로 들려줍니다. ${say(`앱은 무료입니다. iPhone과 iPad 앱은 ${launch}에 나옵니다.`, "iPhone과 iPad 앱도 있으며, 모두 무료입니다.")}`,
    download: "Mac App Store에서 다운로드",
    get: "SonoKeep 받기",
    languageNote: `${say(`지금 App Store에 있는 버전은 영어로 되어 있습니다. 한국어는 ${launch}에 나오는 버전 1.1부터 지원합니다.`, "Mac, iPhone, iPad에서 모두 한국어로 쓸 수 있습니다.")}`,
    screenshot: "Mac의 SonoKeep. 앨범 커버가 나열되어 있고 옆에 앨범 정보가 표시된 화면",
    features: {
      heading: ["직접 소장한", "음악을 위해"],
      intro: "SonoKeep은 폴더를 원래 자리에서 그대로 읽습니다. 사용자가 원하지 않는 한 파일 내용을 바꾸지 않습니다.",
      items: [
        ["쓰던 라이브러리 가져오기", "Apple Music, MusicBee, foobar2000, Swinsian에서 플레이리스트, 별점, 재생 횟수를 가져옵니다. 무엇이 바뀌는지 먼저 확인한 다음 적용할 수 있습니다."],
        ["무엇이든 찾기", "노래, 앨범, 아티스트, 장르를 입력하는 즉시 검색합니다. 커버나 열 브라우저로 둘러볼 수도 있습니다. 클래식은 작곡가, 작품, 악장으로 찾아보는 전용 보기가 있습니다."],
        ["제대로 듣기", "라이브 앨범도 교향곡도 끊김 없이 이어집니다. 이퀄라이저도 있습니다. USB DAC에는 곡마다 원래 샘플 레이트 그대로 보내며, 독점 모드도 지원합니다."],
        ["깔끔하게 정리하기", "태그와 커버를 한 곡씩 또는 한꺼번에 고칩니다. ‘안전한 태그 쓰기’를 켜기 전까지 편집한 태그는 SonoKeep 안에만 남습니다. 켜면 파일을 바꾸기 전에 백업을 만들어 둡니다."],
        ["진짜 무손실인지 확인하기", "‘무손실’ 파일이 사실은 MP3에서 변환된 것이 아닌지 스펙트로그램으로 살펴볼 수 있습니다. 중복 찾기로 더 좋은 쪽을 남길 수 있습니다."],
        ["가지고 다니기", "플레이리스트나 라이브러리 전체를 SD 카드, USB 드라이브, 휴대용 플레이어, Rockbox를 설치한 iPod으로 복사합니다."],
      ],
    },
    formats: "Mac에서 재생하는 12가지 포맷",
    mobile: {
      heading: ["곧", "밖에서도"],
      text: `${say(`iPhone과 iPad용 SonoKeep은 ${launch}에 나옵니다. 음악`, "SonoKeep은 iPhone과 iPad에서도 쓸 수 있습니다. 음악")}, 플레이리스트, 별점, 재생 횟수를 내 Wi-Fi로 Mac과 동기화합니다. 클라우드도 계정도 필요 없습니다.`,
      ipad: "iPad의 SonoKeep. 커버 옆에 가사가 표시된 화면",
      iphone: "iPhone의 SonoKeep. 재생 중인 곡 화면",
    },
    faq: {
      heading: ["자주 묻는", "질문"],
      items: [
        { question: "SonoKeep은 얼마인가요?", answer: "앱은 무료이고 계정도, 광고도, 구독도 없습니다. 소스 코드는 공개되어 있습니다." },
        { question: "Mac에서 FLAC을 변환하지 않고 재생할 수 있나요?", answer: `네. Apple의 음악 앱은 FLAC 파일을 지원하지 않지만 SonoKeep은 재생합니다. 지원하는 포맷은 ${FORMATS}입니다.` },
        { question: "SonoKeep이 내 파일을 바꾸나요?", answer: "마음대로 바꾸지 않습니다. 파일은 원래 폴더에 그대로 있습니다. 고친 태그는 먼저 SonoKeep 라이브러리에만 저장됩니다. ‘안전한 태그 쓰기’를 켜면 기존 태그를 백업한 뒤 파일에 씁니다." },
        { question: "어떤 Mac에서 쓸 수 있나요?", answer: "macOS 14 Sonoma 이상이 설치된 Apple Silicon 및 Intel Mac에서 쓸 수 있습니다." + sayFixed(" macOS 14와 15에서는 버전 1.0.1이 필요합니다. App Store에 아직 1.0.0이 표시된다면 업데이트가 Apple의 심사를 기다리는 중입니다.", "") },
        { question: "한국어로 쓸 수 있나요?", answer: `${say(`${launch}부터 쓸 수 있습니다. 버전 1.1은 한국어, 영어, 독일어, 스페인어, 프랑스어, 일본어, 중국어(간체)를 지원합니다. 지금 나와 있는 Mac 버전 1.0은 영어로 되어 있습니다.`, "네, 버전 1.1부터 쓸 수 있습니다. 한국어, 영어, 독일어, 스페인어, 프랑스어, 일본어, 중국어(간체)를 지원합니다.")}` },
      ],
    },
    closing: {
      heading: ["SonoKeep을", "무료로"],
      text: `${say(`Mac용 SonoKeep은 지금 Mac App Store에 있습니다. iPhone과 iPad 앱은 ${launch}에 나옵니다.`, "Mac, iPhone, iPad용 SonoKeep이 App Store에 있습니다.")}`,
      requirements: "macOS 14 Sonoma 이상(Apple Silicon 및 Intel) · iOS 및 iPadOS 17.0 이상 · 오픈 소스 · 계정과 구독 없음",
    },
    english: "영어로 더 알아보기",
    links: { features: "기능", compare: "플레이어 17개 비교", guides: "가이드", faq: "자주 묻는 질문", support: "지원", privacy: "개인정보", source: "GitHub의 소스 코드" },
    footer: "바닥글",
    builtBy: "만든 사람",
  }),

  "zh-hans": launch => ({
    title: "SonoKeep：Mac、iPhone 和 iPad 本地音乐播放器",
    description: "免费的本地音乐播放器，播放你自己的音乐文件。在 Mac 上离线听 FLAC、MP3 和高解析度音频，编辑标签，还能把以前的资料库带过来。无需账号。",
    skip: "跳到正文",
    dark: "深色外观",
    heading: ["你的音乐", "始终属于你"],
    lead: `从 CD 抓取的专辑、买来的音乐、多年前的 MP3，SonoKeep 把它们整理成 Mac 上的一个资料库，离线就能听。${say(`App 免费。iPhone 和 iPad 版将于 ${launch}推出。`, "App 免费，也有 iPhone 和 iPad 版。")}`,
    download: "在 Mac App Store 下载",
    get: "获取 SonoKeep",
    languageNote: `${say(`App Store 里现在的版本是英文界面。简体中文将随 1.1 版于 ${launch}推出。`, "Mac、iPhone 和 iPad 版都有简体中文界面。")}`,
    screenshot: "Mac 上的 SonoKeep：一排排专辑封面，旁边是专辑详情",
    features: {
      heading: ["为你自己的", "音乐而做"],
      intro: "SonoKeep 直接读取原来的文件夹。除非你要求，否则它不会改动文件内容。",
      items: [
        ["把以前的资料库带过来", "从 Apple Music、MusicBee、foobar2000 和 Swinsian 导入播放列表、评分和播放次数。导入前可以先预览会有哪些变化。"],
        ["什么都找得到", "歌曲、专辑、艺人和流派，边输入边出结果。也可以按封面浏览，或使用分栏浏览器。古典音乐有专门的视图，按作曲家、作品和乐章浏览。"],
        ["好好听", "现场专辑和交响曲会连续播放，曲间没有停顿。也有均衡器。接上 USB DAC 时，每首歌都按自己的采样率输出，还支持独占模式。"],
        ["保持整洁", "标签和封面可以逐首修改，也可以批量修改。在你打开“安全标签写入”之前，标签的修改只保存在 SonoKeep 里。打开之后，写入文件前会先备份。"],
        ["是不是真无损", "用频谱图检查“无损”文件是不是其实由 MP3 转换而来。重复项查找会帮你留下更好的那一份。"],
        ["随身带走", "把播放列表或整个资料库拷贝到 SD 卡、U 盘、便携播放器，或装了 Rockbox 的 iPod。"],
      ],
    },
    formats: "Mac 版支持 12 种格式",
    mobile: {
      heading: ["很快", "就能带出门"],
      text: `${say(`iPhone 和 iPad 版将于 ${launch}推出。通过`, "SonoKeep 也有 iPhone 和 iPad 版。通过")}你自己的 Wi-Fi，与 Mac 同步音乐、播放列表、评分和播放次数，不经过云端，也不需要账号。`,
      ipad: "iPad 上的 SonoKeep：封面旁边显示歌词",
      iphone: "iPhone 上的 SonoKeep：正在播放的歌曲",
    },
    faq: {
      heading: ["常见", "问题"],
      items: [
        { question: "SonoKeep 多少钱？", answer: "App 免费，不用注册账号，没有广告，也没有订阅。源代码公开。" },
        { question: "在 Mac 上不转换格式，能直接播放 FLAC 吗？", answer: `可以。Apple 的“音乐”App 不接受 FLAC 文件，SonoKeep 可以直接播放。支持的格式有：${FORMATS}。` },
        { question: "SonoKeep 会改动我的文件吗？", answer: "不会自作主张。文件留在原来的文件夹里。你改过的标签，先只保存在 SonoKeep 的资料库中。打开“安全标签写入”后，它会先备份原来的标签，再写入文件。" },
        { question: "哪些 Mac 可以用？", answer: "装有 macOS 14 Sonoma 或更高版本的 Mac 都可以用，Apple 芯片和 Intel 均可。" + sayFixed("在 macOS 14 和 15 上，需要 1.0.1 版。如果 App Store 仍显示 1.0.0，说明更新正在等待 Apple 审核。", "") },
        { question: "有中文界面吗？", answer: `${say(`${launch}起就有。1.1 版支持简体中文、英语、德语、西班牙语、法语、日语和韩语。现在的 Mac 版 1.0 是英文界面。`, "有，从 1.1 版开始。支持简体中文、英语、德语、西班牙语、法语、日语和韩语。")}` },
      ],
    },
    closing: {
      heading: ["SonoKeep，", "免费获取"],
      text: `${say(`Mac 版已在 Mac App Store 上架。iPhone 和 iPad 版将于 ${launch}推出。`, "Mac、iPhone 和 iPad 版都已在 App Store 上架。")}`,
      requirements: "macOS 14 Sonoma 或更高版本（Apple 芯片和 Intel）· iOS 和 iPadOS 17.0 或更高版本 · 开源 · 无需账号，没有订阅",
    },
    english: "更多内容（英文）",
    links: { features: "功能", compare: "17 款播放器对比", guides: "指南", faq: "常见问题", support: "支持", privacy: "隐私", source: "GitHub 上的源代码" },
    footer: "页脚",
    builtBy: "开发者",
  }),
};
