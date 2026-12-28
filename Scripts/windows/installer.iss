; Polyvibe's Windows installer (#513): for the current user, without administrator rights. Compiled by
; installer.ps1, which gives Source, Version, FileVersion, Build, HostProtocol and
; Compression.
;
; - Installing over a version replaces the program and never touches the user's data, which is not in
;   its folder (%LOCALAPPDATA%\com.hadrienl.VibeManager). Polyvibe's window must be closed first. The
;   agents left running are not stopped: their terminal host runs from Polyvibe.exe, which is renamed
;   rather than written over, and the new version takes them back (ExecutablePeerVerifier).
; - Polyvibe runs it for an update (#515), as the last thing it does: /VERYSILENT /UPDATE, which waits
;   for that window to be gone, and /RELAUNCH=<program>, which opens Polyvibe again, that program if the
;   installation failed.
; - The two components of Microsoft's it needs are not in it (#514): one that is missing is downloaded
;   from Microsoft, checked, then installed, all before the first file of Polyvibe is written. Without
;   them nothing is installed, and a silent installation ends with the code 7. An update alone goes on
;   without WebView2: the web view then says what is missing.
; - Uninstalling removes the program and keeps the data. Agents still running are stopped, once the
;   user has agreed.

#define Mutex "Polyvibe-first-instance-com.hadrienl.VibeManager"

; The Windows App Runtime 1.5, the version the WinUI bindings were generated against (1.5.9): one file,
; checked against its hash. Scripts/ci/components-windows.ps1 gives others, to see them refused.
#ifndef AppRuntimeUrl
  #define AppRuntimeUrl "https://download.microsoft.com/download/4f5a8b87-f017-485d-8cf7-c16e82671dbe/WindowsAppRuntimeInstall-x64.exe"
#endif
#ifndef AppRuntimeHash
  #define AppRuntimeHash "7418DC8DC18CFEE1CDC1B087A326EA6FD66E2E3A5E1C76D49FA948737A83A45E"
#endif
; WebView2's bootstrapper, at Microsoft's permanent address. The file there changes with its versions,
; so a hash would refuse the next one: Microsoft's signature is checked instead.
#ifndef WebView2Url
  #define WebView2Url "https://go.microsoft.com/fwlink/p/?LinkId=2124703"
#endif

[Setup]
AppId={{0E80CD9A-6703-46CE-83D5-B6986CCA3603}
AppName=Polyvibe
AppVersion={#Version}
AppVerName=Polyvibe {#Version}
AppPublisher=Hadrien Lanneau
AppPublisherURL=https://polyvibe.dev/
VersionInfoVersion={#FileVersion}
; Read by the version before (WinSparkleInstaller). The product's version stays Polyvibe.exe's, which
; the code signature asks for (#514).
VersionInfoTextVersion={#Build}+host.{#HostProtocol}
VersionInfoProductTextVersion={#Version}
PrivilegesRequired=lowest
DefaultDirName={autopf}\Polyvibe
; The program stays at one path: the agents' hooks and tools name it.
DisableDirPage=yes
DisableProgramGroupPage=yes
; Windows 10 1809, the first with ConPTY.
MinVersion=10.0.17763
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Held by Polyvibe's window on the usual data folder (WinUIApartment.choose). Restart Manager, which
; would close the terminal host and its agents with it, is left out.
AppMutex={#Mutex}
CloseApplications=no
Compression={#Compression}
SolidCompression=yes
; Asked only when Windows speaks none of them.
ShowLanguageDialog=auto
LZMAUseSeparateProcess=yes
LZMANumBlockThreads=4
WizardStyle=modern
SetupIconFile=..\..\App\VibeManagerWindows\Polyvibe.ico
UninstallDisplayName=Polyvibe
UninstallDisplayIcon={app}\Polyvibe.exe
OutputBaseFilename=Polyvibe-windows-x64-setup

; The 17 languages (docs/localization.md). The three in `languages` are not in Inno Setup itself.
[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ar"; MessagesFile: "compiler:Languages\Arabic.isl"
Name: "de"; MessagesFile: "compiler:Languages\German.isl"
Name: "es"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "fr"; MessagesFile: "compiler:Languages\French.isl"
Name: "hi"; MessagesFile: "languages\Hindi.isl"
Name: "it"; MessagesFile: "compiler:Languages\Italian.isl"
Name: "ja"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "ko"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "nl"; MessagesFile: "compiler:Languages\Dutch.isl"
Name: "pl"; MessagesFile: "compiler:Languages\Polish.isl"
Name: "pt_BR"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "tr"; MessagesFile: "compiler:Languages\Turkish.isl"
Name: "uk"; MessagesFile: "compiler:Languages\Ukrainian.isl"
Name: "zh_Hans"; MessagesFile: "languages\ChineseSimplified.isl"
Name: "zh_Hant"; MessagesFile: "languages\ChineseTraditional.isl"

; No message without its language: the compiler then refuses one missing in any of them.
[CustomMessages]
en.InstallingComponent=Installing %1…
ar.InstallingComponent=جارٍ تثبيت %1…
de.InstallingComponent=%1 wird installiert …
es.InstallingComponent=Instalando %1…
fr.InstallingComponent=Installation de %1…
hi.InstallingComponent=%1 इंस्टॉल हो रहा है…
it.InstallingComponent=Installazione di %1…
ja.InstallingComponent=%1をインストール中…
ko.InstallingComponent=%1 설치 중…
nl.InstallingComponent=%1 installeren…
pl.InstallingComponent=Instalowanie: %1…
pt_BR.InstallingComponent=Instalando %1…
ru.InstallingComponent=Установка: %1…
tr.InstallingComponent=%1 yükleniyor…
uk.InstallingComponent=Встановлення: %1…
zh_Hans.InstallingComponent=正在安装 %1…
zh_Hant.InstallingComponent=正在安裝 %1…
en.ComponentNotDownloaded=%1, which Polyvibe needs, could not be downloaded from Microsoft. Check the Internet connection.
ar.ComponentNotDownloaded=تعذّر تنزيل %1 من Microsoft، وهو ضروري لعمل Polyvibe. تحقّق من الاتصال بالإنترنت.
de.ComponentNotDownloaded=%1 wird von Polyvibe benötigt, konnte aber nicht von Microsoft heruntergeladen werden. Prüfe die Internetverbindung.
es.ComponentNotDownloaded=No se ha podido descargar de Microsoft %1, que Polyvibe necesita. Comprueba la conexión a Internet.
fr.ComponentNotDownloaded=%1, dont Polyvibe a besoin, n’a pas pu être téléchargé chez Microsoft. Vérifiez la connexion à Internet.
hi.ComponentNotDownloaded=%1, जिसकी Polyvibe को ज़रूरत है, Microsoft से डाउनलोड नहीं हो सका। इंटरनेट कनेक्शन जाँचें।
it.ComponentNotDownloaded=Impossibile scaricare da Microsoft %1, necessario a Polyvibe. Controlla la connessione a Internet.
ja.ComponentNotDownloaded=Polyvibeに必要な%1をMicrosoftからダウンロードできませんでした。インターネット接続を確認してください。
ko.ComponentNotDownloaded=Polyvibe에 필요한 %1을(를) Microsoft에서 다운로드할 수 없습니다. 인터넷 연결을 확인하십시오.
nl.ComponentNotDownloaded=%1, dat Polyvibe nodig heeft, kon niet bij Microsoft worden gedownload. Controleer de internetverbinding.
pl.ComponentNotDownloaded=Nie udało się pobrać z serwerów Microsoft składnika %1, którego potrzebuje Polyvibe. Sprawdź połączenie z internetem.
pt_BR.ComponentNotDownloaded=Não foi possível baixar da Microsoft o %1, de que o Polyvibe precisa. Verifique a conexão com a Internet.
ru.ComponentNotDownloaded=Не удалось скачать с сайта Microsoft компонент %1, который нужен Polyvibe. Проверьте подключение к интернету.
tr.ComponentNotDownloaded=Polyvibe için gereken %1 Microsoft’tan indirilemedi. İnternet bağlantısını denetleyin.
uk.ComponentNotDownloaded=Не вдалося завантажити з сайту Microsoft компонент %1, потрібний Polyvibe. Перевірте з’єднання з інтернетом.
zh_Hans.ComponentNotDownloaded=无法从 Microsoft 下载 Polyvibe 所需的 %1。请检查互联网连接。
zh_Hant.ComponentNotDownloaded=無法從 Microsoft 下載 Polyvibe 所需的 %1。請檢查網際網路連線。
en.ComponentNotVerified=The file downloaded for %1 could not be verified as Microsoft's. It was deleted without being opened.
ar.ComponentNotVerified=تعذّر التحقّق من أن الملف الذي نُزّل من أجل %1 صادر عن Microsoft. حُذف من دون فتحه.
de.ComponentNotVerified=Für die heruntergeladene Datei zu %1 konnte nicht bestätigt werden, dass sie von Microsoft stammt. Sie wurde ungeöffnet gelöscht.
es.ComponentNotVerified=No se ha podido verificar que el archivo descargado para %1 sea de Microsoft. Se ha eliminado sin abrirlo.
fr.ComponentNotVerified=Impossible de vérifier que le fichier téléchargé pour %1 vient bien de Microsoft. Il a été supprimé sans être ouvert.
hi.ComponentNotVerified=%1 के लिए डाउनलोड की गई फ़ाइल Microsoft की है, इसकी पुष्टि नहीं हो सकी। उसे बिना खोले हटा दिया गया।
it.ComponentNotVerified=Impossibile verificare che il file scaricato per %1 sia di Microsoft. È stato eliminato senza aprirlo.
ja.ComponentNotVerified=%1用にダウンロードしたファイルがMicrosoftのものであることを確認できませんでした。ファイルは開かずに削除しました。
ko.ComponentNotVerified=%1용으로 다운로드한 파일이 Microsoft의 파일인지 확인할 수 없습니다. 파일을 열지 않고 삭제했습니다.
nl.ComponentNotVerified=Er kon niet worden vastgesteld dat het gedownloade bestand voor %1 van Microsoft is. Het is ongeopend verwijderd.
pl.ComponentNotVerified=Nie udało się potwierdzić, że plik pobrany dla składnika %1 pochodzi od firmy Microsoft. Usunięto go bez otwierania.
pt_BR.ComponentNotVerified=Não foi possível verificar se o arquivo baixado para o %1 é da Microsoft. Ele foi apagado sem ser aberto.
ru.ComponentNotVerified=Не удалось подтвердить, что файл, скачанный для %1, принадлежит Microsoft. Он удалён и не открывался.
tr.ComponentNotVerified=%1 için indirilen dosyanın Microsoft’a ait olduğu doğrulanamadı. Dosya açılmadan silindi.
uk.ComponentNotVerified=Не вдалося підтвердити, що файл, завантажений для %1, належить Microsoft. Його видалено, не відкриваючи.
zh_Hans.ComponentNotVerified=无法验证为 %1 下载的文件是否来自 Microsoft。该文件未被打开，已删除。
zh_Hant.ComponentNotVerified=無法驗證為 %1 下載的檔案是否來自 Microsoft。該檔案未開啟，已刪除。
en.ComponentNotInstalled=Microsoft's installer could not install %1, which Polyvibe needs.
ar.ComponentNotInstalled=لم يتمكّن مثبّت Microsoft من تثبيت %1، وهو ضروري لعمل Polyvibe.
de.ComponentNotInstalled=Das Installationsprogramm von Microsoft konnte %1 nicht installieren, das Polyvibe benötigt.
es.ComponentNotInstalled=El instalador de Microsoft no ha podido instalar %1, que Polyvibe necesita.
fr.ComponentNotInstalled=L’installeur de Microsoft n’a pas pu installer %1, dont Polyvibe a besoin.
hi.ComponentNotInstalled=Microsoft का इंस्टॉलर %1 को इंस्टॉल नहीं कर सका, जिसकी Polyvibe को ज़रूरत है।
it.ComponentNotInstalled=Il programma di installazione di Microsoft non è riuscito a installare %1, necessario a Polyvibe.
ja.ComponentNotInstalled=Microsoftのインストーラーは、Polyvibeに必要な%1をインストールできませんでした。
ko.ComponentNotInstalled=Microsoft 설치 프로그램이 Polyvibe에 필요한 %1을(를) 설치하지 못했습니다.
nl.ComponentNotInstalled=Het installatieprogramma van Microsoft kon %1, dat Polyvibe nodig heeft, niet installeren.
pl.ComponentNotInstalled=Instalator firmy Microsoft nie zdołał zainstalować składnika %1, którego potrzebuje Polyvibe.
pt_BR.ComponentNotInstalled=O instalador da Microsoft não conseguiu instalar o %1, de que o Polyvibe precisa.
ru.ComponentNotInstalled=Установщику Microsoft не удалось установить компонент %1, который нужен Polyvibe.
tr.ComponentNotInstalled=Microsoft’un yükleyicisi, Polyvibe için gereken %1 bileşenini yükleyemedi.
uk.ComponentNotInstalled=Інсталятору Microsoft не вдалося встановити компонент %1, потрібний Polyvibe.
zh_Hans.ComponentNotInstalled=Microsoft 的安装程序未能安装 Polyvibe 所需的 %1。
zh_Hant.ComponentNotInstalled=Microsoft 的安裝程式未能安裝 Polyvibe 所需的 %1。
en.ComponentAdvice=You can install it yourself from Microsoft, then run this installer again:%n%1%n%nNo file of Polyvibe was installed or changed.
ar.ComponentAdvice=يمكنك تثبيته بنفسك من Microsoft، ثم تشغيل هذا المثبّت من جديد:%n%1%n%nلم يُثبَّت أي ملف من Polyvibe ولم يُغيَّر.
de.ComponentAdvice=Du kannst es selbst von Microsoft installieren und dieses Installationsprogramm dann erneut starten:%n%1%n%nEs wurde keine Datei von Polyvibe installiert oder geändert.
es.ComponentAdvice=Puedes instalarlo tú desde Microsoft y volver a ejecutar este instalador:%n%1%n%nNo se ha instalado ni modificado ningún archivo de Polyvibe.
fr.ComponentAdvice=Vous pouvez l’installer vous-même depuis Microsoft, puis relancer cet installeur :%n%1%n%nAucun fichier de Polyvibe n’a été installé ni modifié.
hi.ComponentAdvice=आप इसे Microsoft से खुद इंस्टॉल कर सकते हैं, फिर यह इंस्टॉलर दोबारा चलाएँ:%n%1%n%nPolyvibe की कोई फ़ाइल न इंस्टॉल हुई, न बदली गई।
it.ComponentAdvice=Puoi installarlo da Microsoft, poi eseguire di nuovo questo programma di installazione:%n%1%n%nNessun file di Polyvibe è stato installato o modificato.
ja.ComponentAdvice=Microsoftからご自身でインストールしてから、このインストーラーをもう一度実行できます:%n%1%n%nPolyvibeのファイルはインストールも変更もされていません。
ko.ComponentAdvice=Microsoft에서 직접 설치한 다음 이 설치 프로그램을 다시 실행할 수 있습니다.%n%1%n%nPolyvibe 파일은 설치되거나 변경되지 않았습니다.
nl.ComponentAdvice=Je kunt het zelf bij Microsoft installeren en dit installatieprogramma daarna opnieuw starten:%n%1%n%nEr is geen bestand van Polyvibe geïnstalleerd of gewijzigd.
pl.ComponentAdvice=Możesz zainstalować go samodzielnie ze strony Microsoft, a potem ponownie uruchomić ten instalator:%n%1%n%nŻaden plik Polyvibe nie został zainstalowany ani zmieniony.
pt_BR.ComponentAdvice=Você pode instalá-lo por conta própria pela Microsoft e executar este instalador novamente:%n%1%n%nNenhum arquivo do Polyvibe foi instalado ou alterado.
ru.ComponentAdvice=Вы можете установить его самостоятельно с сайта Microsoft, а затем снова запустить этот установщик:%n%1%n%nНи один файл Polyvibe не был установлен или изменён.
tr.ComponentAdvice=Bileşeni Microsoft’tan kendiniz yükleyip bu yükleyiciyi yeniden çalıştırabilirsiniz:%n%1%n%nPolyvibe’ın hiçbir dosyası yüklenmedi veya değiştirilmedi.
uk.ComponentAdvice=Ви можете встановити його самостійно з сайту Microsoft, а потім знову запустити цей інсталятор:%n%1%n%nЖодного файлу Polyvibe не встановлено й не змінено.
zh_Hans.ComponentAdvice=你可以自行从 Microsoft 安装，然后重新运行此安装程序：%n%1%n%nPolyvibe 的任何文件均未安装或更改。
zh_Hant.ComponentAdvice=你可以自行從 Microsoft 安裝，然後重新執行此安裝程式：%n%1%n%nPolyvibe 的任何檔案均未安裝或變更。
en.FileInUse=%1 is in use by another program, an antivirus for example, and cannot be replaced yet.%n%nWait a moment, then run this installer again: it is safe. No file of Polyvibe was installed or changed.
ar.FileInUse=%1 قيد الاستخدام من قِبل برنامج آخر، كبرنامج مكافحة فيروسات مثلًا، ولا يمكن استبداله الآن.%n%nانتظر لحظة ثم شغّل هذا المثبّت من جديد: لا خطر في ذلك. لم يُثبَّت أي ملف من Polyvibe ولم يُغيَّر.
de.FileInUse=%1 wird gerade von einem anderen Programm verwendet, zum Beispiel einem Virenscanner, und kann noch nicht ersetzt werden.%n%nWarte einen Moment und starte dieses Installationsprogramm dann erneut, das ist unbedenklich. Es wurde keine Datei von Polyvibe installiert oder geändert.
es.FileInUse=Otro programa, por ejemplo un antivirus, está usando %1 y todavía no se puede reemplazar.%n%nEspera un momento y vuelve a ejecutar este instalador: no hay ningún riesgo. No se ha instalado ni modificado ningún archivo de Polyvibe.
fr.FileInUse=%1 est utilisé par un autre programme, un antivirus par exemple, et ne peut pas encore être remplacé.%n%nAttendez un instant, puis relancez cet installeur : c’est sans risque. Aucun fichier de Polyvibe n’a été installé ni modifié.
hi.FileInUse=%1 को कोई दूसरा प्रोग्राम, जैसे एंटीवायरस, इस्तेमाल कर रहा है और उसे अभी बदला नहीं जा सकता।%n%nथोड़ा रुकें, फिर यह इंस्टॉलर दोबारा चलाएँ: यह सुरक्षित है। Polyvibe की कोई फ़ाइल न इंस्टॉल हुई, न बदली गई।
it.FileInUse=%1 è in uso da un altro programma, ad esempio un antivirus, e non può ancora essere sostituito.%n%nAttendi un momento, poi esegui di nuovo questo programma di installazione: non c’è alcun rischio. Nessun file di Polyvibe è stato installato o modificato.
ja.FileInUse=%1はウイルス対策ソフトなど別のプログラムが使用中のため、まだ置き換えられません。%n%n少し待ってから、このインストーラーをもう一度実行してください。再実行しても問題ありません。Polyvibeのファイルはインストールも変更もされていません。
ko.FileInUse=바이러스 백신 등 다른 프로그램이 %1 파일을 사용 중이어서 아직 바꿀 수 없습니다.%n%n잠시 기다린 후 이 설치 프로그램을 다시 실행하십시오. 다시 실행해도 안전합니다. Polyvibe 파일은 설치되거나 변경되지 않았습니다.
nl.FileInUse=%1 wordt gebruikt door een ander programma, bijvoorbeeld een virusscanner, en kan nog niet worden vervangen.%n%nWacht even en start dit installatieprogramma dan opnieuw: dat kan geen kwaad. Er is geen bestand van Polyvibe geïnstalleerd of gewijzigd.
pl.FileInUse=Plik %1 jest używany przez inny program, na przykład antywirusowy, i nie można go jeszcze zastąpić.%n%nZaczekaj chwilę i ponownie uruchom ten instalator: to bezpieczne. Żaden plik Polyvibe nie został zainstalowany ani zmieniony.
pt_BR.FileInUse=%1 está em uso por outro programa, um antivírus por exemplo, e ainda não pode ser substituído.%n%nAguarde um momento e execute este instalador novamente: não há risco. Nenhum arquivo do Polyvibe foi instalado ou alterado.
ru.FileInUse=Файл %1 используется другой программой, например антивирусом, и пока не может быть заменён.%n%nПодождите немного и снова запустите этот установщик: это безопасно. Ни один файл Polyvibe не был установлен или изменён.
tr.FileInUse=%1, virüsten koruma programı gibi başka bir program tarafından kullanılıyor ve henüz değiştirilemiyor.%n%nBiraz bekleyip bu yükleyiciyi yeniden çalıştırın: bunun bir sakıncası yoktur. Polyvibe’ın hiçbir dosyası yüklenmedi veya değiştirilmedi.
uk.FileInUse=Файл %1 використовує інша програма, наприклад антивірус, і його поки не можна замінити.%n%nЗачекайте трохи й знову запустіть цей інсталятор: це безпечно. Жодного файлу Polyvibe не встановлено й не змінено.
zh_Hans.FileInUse=%1 正被其他程序（例如杀毒软件）使用，暂时无法替换。%n%n请稍候，然后重新运行此安装程序：这样做是安全的。Polyvibe 的任何文件均未安装或更改。
zh_Hant.FileInUse=%1 正由其他程式（例如防毒軟體）使用，暫時無法取代。%n%n請稍候，然後重新執行此安裝程式：這樣做是安全的。Polyvibe 的任何檔案均未安裝或變更。
en.StopAgents=Polyvibe is still running in the background, with your agents. Uninstalling stops them.%n%nYour sessions and settings are kept. Continue?
ar.StopAgents=لا يزال Polyvibe يعمل في الخلفية مع وكلائك. ستؤدي إزالة التثبيت إلى إيقافهم.%n%nسيتم الاحتفاظ بجلساتك وإعداداتك. هل تريد المتابعة؟
de.StopAgents=Polyvibe läuft mit deinen Agenten noch im Hintergrund. Die Deinstallation beendet sie.%n%nDeine Sitzungen und Einstellungen bleiben erhalten. Fortfahren?
es.StopAgents=Polyvibe sigue ejecutándose en segundo plano con tus agentes. La desinstalación los detiene.%n%nTus sesiones y ajustes se conservan. ¿Continuar?
fr.StopAgents=Polyvibe tourne encore en arrière-plan, avec vos agents. La désinstallation les arrête.%n%nVos sessions et vos réglages sont conservés. Continuer ?
hi.StopAgents=Polyvibe आपके एजेंटों के साथ अभी भी बैकग्राउंड में चल रहा है। अनइंस्टॉल करने पर वे रुक जाएँगे।%n%nआपके सेशन और सेटिंग्स सुरक्षित रहेंगे। जारी रखें?
it.StopAgents=Polyvibe è ancora in esecuzione in background con i tuoi agenti. La disinstallazione li interrompe.%n%nLe tue sessioni e impostazioni vengono conservate. Continuare?
ja.StopAgents=Polyvibeはエージェントとともにバックグラウンドでまだ動作しています。アンインストールするとエージェントは停止します。%n%nセッションと設定は保持されます。続けますか?
ko.StopAgents=Polyvibe가 에이전트와 함께 아직 백그라운드에서 실행 중입니다. 제거하면 에이전트가 중단됩니다.%n%n세션과 설정은 유지됩니다. 계속하시겠습니까?
nl.StopAgents=Polyvibe draait nog op de achtergrond, met je agents. Verwijderen stopt ze.%n%nJe sessies en instellingen blijven bewaard. Doorgaan?
pl.StopAgents=Polyvibe nadal działa w tle razem z Twoimi agentami. Odinstalowanie ich zatrzyma.%n%nTwoje sesje i ustawienia zostaną zachowane. Kontynuować?
pt_BR.StopAgents=O Polyvibe ainda está em execução em segundo plano, com seus agentes. A desinstalação os interrompe.%n%nSuas sessões e ajustes são mantidos. Continuar?
ru.StopAgents=Polyvibe всё ещё работает в фоне вместе с вашими агентами. Удаление программы их остановит.%n%nВаши сессии и настройки сохранятся. Продолжить?
tr.StopAgents=Polyvibe, ajanlarınızla birlikte hâlâ arka planda çalışıyor. Kaldırma işlemi onları durdurur.%n%nOturumlarınız ve ayarlarınız korunur. Devam edilsin mi?
uk.StopAgents=Polyvibe досі працює у фоновому режимі разом із вашими агентами. Видалення програми їх зупинить.%n%nВаші сеанси й налаштування збережуться. Продовжити?
zh_Hans.StopAgents=Polyvibe 仍在后台运行，你的智能体也在运行。卸载会停止它们。%n%n你的会话和设置会保留。要继续吗？
zh_Hant.StopAgents=Polyvibe 仍在背景執行，你的代理程式也在執行。解除安裝會停止它們。%n%n你的工作階段和設定會保留。要繼續嗎？

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Excludes: "\LISEZMOI.txt,\README.txt"; Flags: ignoreversion recursesubdirs createallsubdirs; BeforeInstall: SetAside

[Icons]
Name: "{autoprograms}\Polyvibe"; Filename: "{app}\Polyvibe.exe"
Name: "{autodesktop}\Polyvibe"; Filename: "{app}\Polyvibe.exe"; Tasks: desktopicon

[Registry]
; The name and the icon of the notifications (#508), which the application writes when it starts.
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\com.hadrienl.VibeManager"; Flags: dontcreatekey uninsdeletekey
; What Windows calls when Polyvibe crashes, which the detailed log writes and takes away (#905).
Root: HKCU; Subkey: "Software\Microsoft\Windows\Windows Error Reporting\RuntimeExceptionHelperModules"; ValueType: none; ValueName: "{app}\PolyvibeCrash.dll"; Flags: dontcreatekey uninsdeletevalue

[Run]
Filename: "{app}\Polyvibe.exe"; Description: "{cm:LaunchProgram,Polyvibe}"; Flags: nowait postinstall skipifsilent

[Code]
type
  // A component of Microsoft's: its installer, what it is checked by (its hash, or Microsoft's
  // signature without one), and the address a person is given.
  TMicrosoftInstaller = record
    Name, Url, Hash, FileName, Parameters, Address: String;
  end;

const
  AppRuntime = 0;
  WebView2 = 1;
  // How long renaming is tried again, in milliseconds: for all the files asked for before the first is
  // written, for all those renamed as they are replaced, and for all those given their names back.
  Patience = 10000;
  ERROR_ACCESS_DENIED = 5;
  ERROR_SHARING_VIOLATION = 32;
  ERROR_LOCK_VIOLATION = 33;

var
  DownloadPage: TDownloadWizardPage;
  InstallPage: TOutputProgressWizardPage;
  // The files renamed by this installation, and whether it went to its end.
  SetAsideFiles: TStringList;
  // What is left of `Patience` for them.
  SetAsidePatience: Integer;
  IsInstalled: Boolean;

function HasParameter(const Name: String): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 1 to ParamCount do
    if CompareText(ParamStr(Index), Name) = 0 then Result := True;
end;

// Before Inno Setup looks at the mutex itself, and gives up: Polyvibe started this and is ending. A
// minute at most.
function InitializeSetup: Boolean;
var
  Attempt: Integer;
begin
  Result := True;
  if HasParameter('/UPDATE') then
    for Attempt := 1 to 240 do
    begin
      if not CheckForMutexes('{#Mutex}') then Break;
      Sleep(250);
    end;
end;

// What /RELAUNCH names, which may run from another folder, the portable archive's; the new version once
// it is installed.
procedure Relaunch;
var
  Path: String;
  Code: Integer;
begin
  Path := ExpandConstant('{param:RELAUNCH}');
  if Path = '' then Exit;
  if IsInstalled then Path := ExpandConstant('{app}\Polyvibe.exe');
  if not Exec(Path, '', ExtractFileDir(Path), SW_SHOWNORMAL, ewNoWait, Code) then
    Log('Not opened again: ' + SysErrorMessage(Code));
end;

// WebView2's own place in the registry, per machine then per user.
function HasWebView2(RootKey: Integer): Boolean;
var
  Version: String;
begin
  Result := RegQueryStringValue(RootKey,
    'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Version)
    and (Version <> '') and (Version <> '0.0.0.0');
end;

function IsWebView2Missing: Boolean;
begin
  Result := not HasWebView2(HKLM32) and not HasWebView2(HKCU);
end;

// The packages of this user, as Windows lists them for the Runtime 1.5 of x64: the framework, which an
// application of the Store may have brought alone, and the one a program that is not from the Store
// needs with it (DDLM, 5001 being 1.5's number). Polyvibe looks for the same (NativeHooks).
function IsWindowsAppRuntimeMissing: Boolean;
var
  Names: TArrayOfString;
  Index: Integer;
  HasFramework, HasLifetimeManager: Boolean;
begin
  if RegGetSubkeyNames(HKCU, 'Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages', Names) then
    for Index := 0 to GetArrayLength(Names) - 1 do
      if Pos('_x64_', Names[Index]) > 0 then
      begin
        if Pos('Microsoft.WindowsAppRuntime.1.5_', Names[Index]) = 1 then HasFramework := True;
        if Pos('Microsoft.WinAppRuntime.DDLM.5001.', Names[Index]) = 1 then HasLifetimeManager := True;
      end;
  Result := not (HasFramework and HasLifetimeManager);
end;

function IsMissing(Component: Integer): Boolean;
begin
  if Component = AppRuntime then Result := IsWindowsAppRuntimeMissing else Result := IsWebView2Missing;
end;

function InstallerOf(Component: Integer): TMicrosoftInstaller;
begin
  if Component = AppRuntime then
  begin
    Result.Name := 'Windows App Runtime 1.5';
    Result.Url := '{#AppRuntimeUrl}';
    Result.Hash := '{#AppRuntimeHash}';
    Result.FileName := 'WindowsAppRuntimeInstall-x64.exe';
    Result.Parameters := '--quiet';
    // Leads to the very file above.
    Result.Address := 'https://aka.ms/windowsappsdk/1.5/1.5.250108004/windowsappruntimeinstall-x64.exe';
  end
  else
  begin
    Result.Name := 'Microsoft Edge WebView2';
    Result.Url := '{#WebView2Url}';
    Result.Hash := '';
    Result.FileName := 'MicrosoftEdgeWebview2Setup.exe';
    Result.Parameters := '/silent /install';
    Result.Address := 'https://aka.ms/webview2installer';
  end;
end;

// Whether Windows finds the signature of a file of {tmp} whole and trusted, and Microsoft's. Its name
// alone is given, from its folder: the folder's, a person's name, would have to be quoted. The modules
// are Windows PowerShell's own: started from PowerShell 7, it would look for them among the other's.
function IsSignedByMicrosoft(const FileName: String): Boolean;
var
  Code: Integer;
begin
  Result := Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -Command "$env:PSModulePath = $PSHOME + ''\Modules'';' +
    ' $signature = Get-AuthenticodeSignature -LiteralPath ''.\' + FileName + ''';' +
    ' if ($signature.Status -eq ''Valid'' -and $signature.SignerCertificate.Subject -like' +
    ' ''CN=Microsoft Corporation, O=Microsoft Corporation, *'') { exit 0 }; exit 1"',
    ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
end;

// Not either when the file cannot be read, an antivirus having taken it for instance.
function IsVerified(const Installer: TMicrosoftInstaller): Boolean;
begin
  try
    if Installer.Hash = '' then
      Result := IsSignedByMicrosoft(Installer.FileName)
    else
      Result := CompareText(GetSHA256OfFile(ExpandConstant('{tmp}\') + Installer.FileName), Installer.Hash) = 0;
  except
    Log('Not read: ' + GetExceptionMessage);
    Result := False;
  end;
end;

function WithAdvice(const Cause: String; const Installer: TMicrosoftInstaller): String;
begin
  Result := Cause + #13#10#13#10 + FmtMessage(CustomMessage('ComponentAdvice'), [Installer.Address]);
end;

function Failure(const Cause: String; const Installer: TMicrosoftInstaller): String;
begin
  Result := WithAdvice(FmtMessage(CustomMessage(Cause), [Installer.Name]), Installer);
end;

// The reason why a component could not be had, or nothing. A file that is not verified is deleted.
function DownloadInstaller(const Installer: TMicrosoftInstaller): String;
begin
  Result := '';
  Log('Downloading ' + Installer.Name + ': ' + Installer.Url);
  try
    DownloadPage.Clear;
    DownloadPage.Add(Installer.Url, Installer.FileName, '');
    DownloadPage.Download;
  except
    Log('Not downloaded: ' + GetExceptionMessage);
    // Stopped by the person, the connection is not to blame.
    if DownloadPage.AbortedByUser then
      Result := WithAdvice(Installer.Name + ': ' + SetupMessage(msgErrorDownloadAborted), Installer)
    else
      Result := Failure('ComponentNotDownloaded', Installer);
    Exit;
  end;
  if IsVerified(Installer) then
    Log('Verified: ' + Installer.FileName)
  else
  begin
    Log('Not verified, deleted: ' + Installer.FileName);
    DeleteFile(ExpandConstant('{tmp}\') + Installer.FileName);
    Result := Failure('ComponentNotVerified', Installer);
  end;
end;

function RunInstaller(const Installer: TMicrosoftInstaller; Component: Integer): String;
var
  Code, Attempt: Integer;
  IsStarted: Boolean;
begin
  Result := '';
  InstallPage.SetText(FmtMessage(CustomMessage('InstallingComponent'), [Installer.Name]), '');
  IsStarted := Exec(ExpandConstant('{tmp}\') + Installer.FileName, Installer.Parameters, '', SW_HIDE,
    ewWaitUntilTerminated, Code);
  if IsStarted then
    Log(Format('%s ended with the code %d', [Installer.FileName, Code]))
  else
    Log(Installer.FileName + ' did not start: ' + SysErrorMessage(Code));
  // Whether it is there says more than the code, which may be an error when a newer one is. Windows may
  // take a moment to list it.
  if IsStarted then
    for Attempt := 1 to 20 do
    begin
      if not IsMissing(Component) then Exit;
      if Code <> 0 then Break;
      Sleep(500);
    end;
  Result := Failure('ComponentNotInstalled', Installer);
end;

procedure InitializeWizard;
begin
  DownloadPage := CreateDownloadPage(SetupMessage(msgWizardPreparing), SetupMessage(msgPreparingDesc), nil);
  DownloadPage.ShowBaseNameInsteadOfUrl := True;
  InstallPage := CreateOutputProgressPage(SetupMessage(msgWizardPreparing), SetupMessage(msgPreparingDesc));
end;

// Polyvibe is on this computer already, here or, for the portable archive that updates itself, elsewhere.
function IsUpdate: Boolean;
begin
  Result := HasParameter('/UPDATE') or FileExists(ExpandConstant('{app}\Polyvibe.exe'));
end;

// WebView2 alone, for an update, may be done without: the version before did, and its web view says what
// to install. Not when the person stopped the download, who then stops the update.
function IsDispensable(Component: Integer): Boolean;
begin
  Result := (Component = WebView2) and IsUpdate and not DownloadPage.AbortedByUser;
end;

// Windows' own renaming: Inno Setup's does not say why it is refused.
function MoveFileOfWindows(Path, NewPath: String): BOOL;
external 'MoveFileW@kernel32.dll stdcall setuponly';

// Renames, and gives Windows' error, or 0. A program that reads the file, as an antivirus does, may hold
// it for a moment (#925): it is tried again while some of `Left` remains. The log has the file, the
// error and how long it took.
function RenamePatiently(const Path, NewPath: String; var Left: Integer): Integer;
var
  Waited: Integer;
begin
  Waited := 0;
  while True do
  begin
    if MoveFileOfWindows(Path, NewPath) then
    begin
      if Waited > 0 then Log('Let go after ' + IntToStr(Waited) + ' ms: ' + Path);
      Result := 0;
      Exit;
    end;
    Result := DLLGetLastError;
    if Waited = 0 then
      Log('Held: ' + Path + ' (' + IntToStr(Result) + ', ' + SysErrorMessage(Result) + ')');
    if (Left <= 0) or ((Result <> ERROR_ACCESS_DENIED) and (Result <> ERROR_SHARING_VIOLATION)
      and (Result <> ERROR_LOCK_VIOLATION)) then Break;
    Sleep(250);
    Left := Left - 250;
    Waited := Waited + 250;
  end;
  Log('Given up after ' + IntToStr(Waited) + ' ms: ' + Path + ' (' + IntToStr(Result) + ', '
    + SysErrorMessage(Result) + ')');
end;

// A program or a library already there that another program holds, or none. Each is given the name it
// has: Windows asks for the same rights, and nothing changes. Asked before the first file is written,
// since Inno Setup then only offers to delete it again, which is always refused for a program that runs.
// Any other refusal, such as rights that are missing, is left to Inno Setup, which has words for it.
function HeldFile: String;
var
  Found: TFindRec;
  Folder, Kind: String;
  Left, Code: Integer;
begin
  Result := '';
  Left := Patience;
  Folder := AddBackslash(ExpandConstant('{app}'));
  if not FindFirst(Folder + '*', Found) then Exit;
  try
    repeat
      Kind := Lowercase(ExtractFileExt(Found.Name));
      if (Found.Attributes and FILE_ATTRIBUTE_DIRECTORY = 0) and ((Kind = '.exe') or (Kind = '.dll')) then
      begin
        Code := RenamePatiently(Folder + Found.Name, Folder + Found.Name, Left);
        if (Code = ERROR_SHARING_VIOLATION) or (Code = ERROR_LOCK_VIOLATION) then Result := Found.Name;
      end;
    until (Result <> '') or not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// Before anything of Polyvibe is written. What is missing is all downloaded and verified before any of
// it is run. What this returns is shown in the window, which can go back and try again; a silent
// installation writes it in its log and ends with the code 7.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Missing: array[0..1] of Boolean;
  Component: Integer;
  Installer: TMicrosoftInstaller;
  Held: String;
begin
  Result := '';
  Held := HeldFile;
  if Held <> '' then
  begin
    Result := FmtMessage(CustomMessage('FileInUse'), [Held]);
    Exit;
  end;
  for Component := AppRuntime to WebView2 do Missing[Component] := IsMissing(Component);
  if not Missing[AppRuntime] and not Missing[WebView2] then Exit;
  DownloadPage.Show;
  try
    for Component := AppRuntime to WebView2 do
      if Missing[Component] and (Result = '') then
      begin
        Installer := InstallerOf(Component);
        Result := DownloadInstaller(Installer);
        if (Result <> '') and IsDispensable(Component) then
        begin
          Log('The update goes on without ' + Installer.Name);
          Missing[Component] := False;
          Result := '';
        end;
      end;
  finally
    DownloadPage.Hide;
  end;
  if Result <> '' then Exit;
  InstallPage.Show;
  try
    for Component := AppRuntime to WebView2 do
    begin
      InstallPage.SetProgress(Component, WebView2 + 1);
      if Missing[Component] and (Result = '') then
      begin
        Installer := InstallerOf(Component);
        Result := RunInstaller(Installer, Component);
        if (Result <> '') and IsDispensable(Component) then
        begin
          Log('The update goes on without ' + Installer.Name);
          Result := '';
        end;
      end;
    end;
  finally
    InstallPage.Hide;
  end;
end;

// The files renamed by an installation, in the program's folder and those inside it. The ones still in
// use stay until the next installation, or the removal.
procedure RemoveReplaced(const Folder: String);
var
  Found: TFindRec;
begin
  if not FindFirst(AddBackslash(Folder) + '*', Found) then Exit;
  try
    repeat
      if Found.Attributes and FILE_ATTRIBUTE_DIRECTORY <> 0 then
      begin
        if (Found.Name <> '.') and (Found.Name <> '..') then
          RemoveReplaced(AddBackslash(Folder) + Found.Name);
      end
      else if Lowercase(ExtractFileExt(Found.Name)) = '.replaced' then
        DeleteFile(AddBackslash(Folder) + Found.Name);
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

// Every file already there is renamed just before the new one is put under its name: a program or a
// library in use cannot be written over but can be renamed, and an installation that fails gives them
// all their names back. ExecutablePeerVerifier knows a program renamed so.
procedure SetAside;
var
  Path, Aside: String;
  Number: Integer;
begin
  Path := ExpandConstant(CurrentFileName);
  if not FileExists(Path) then Exit;
  Number := 1;
  repeat
    Aside := Path + '.' + IntToStr(Number) + '.replaced';
    Number := Number + 1;
  until not FileExists(Aside);
  if RenamePatiently(Path, Aside, SetAsidePatience) = 0 then
  begin
    if SetAsideFiles = nil then SetAsideFiles := TStringList.Create;
    SetAsideFiles.Add(Path + '=' + Aside);
  end
  else
    Log('Not renamed: ' + Path);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then
  begin
    SetAsidePatience := Patience;
    RemoveReplaced(ExpandConstant('{app}'));
  end;
  if CurStep = ssPostInstall then
  begin
    IsInstalled := True;
    RemoveReplaced(ExpandConstant('{app}'));
  end;
end;

procedure RestoreAside;
var
  Index, Middle, Left: Integer;
  Line, Path: String;
begin
  if IsInstalled or (SetAsideFiles = nil) then Exit;
  Left := Patience;
  for Index := 0 to SetAsideFiles.Count - 1 do
  begin
    Line := SetAsideFiles[Index];
    Middle := Pos('=', Line);
    Path := Copy(Line, 1, Middle - 1);
    if not FileExists(Path) then RenamePatiently(Copy(Line, Middle + 1, Length(Line)), Path, Left);
  end;
end;

// Cancelled or failed: Inno Setup has taken its files back, and the renamed ones their names.
procedure DeinitializeSetup;
begin
  RestoreAside;
  Relaunch;
end;

// The processes that run from the program's folder, whatever their file is called now: their number,
// each one stopped if asked. None when Windows does not say.
function ProgramProcesses(Stop: Boolean): Integer;
var
  Locator, Service, Found, Process: Variant;
  Folder, Path: String;
  Index: Integer;
begin
  Result := 0;
  Folder := Lowercase(AddBackslash(ExpandConstant('{app}')));
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Service := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Service.ExecQuery('SELECT * FROM Win32_Process WHERE Name LIKE ''Polyvibe.exe%''');
    for Index := 0 to Found.Count - 1 do
    begin
      Process := Found.ItemIndex(Index);
      // Null for a process Windows says nothing of.
      if not VarIsNull(Process.ExecutablePath) then
      begin
        Path := Process.ExecutablePath;
        if Pos(Folder, Lowercase(Path)) = 1 then
        begin
          Result := Result + 1;
          if Stop then Process.Terminate(0);
        end;
      end;
    end;
  except
    Log('The processes could not be read: ' + GetExceptionMessage);
  end;
end;

// Asked with the window open too: Inno Setup then asks to close it (AppMutex), but says nothing of the
// agents, which go on once it is closed.
function InitializeUninstall: Boolean;
begin
  Result := True;
  if UninstallSilent then Exit;
  if ProgramProcesses(False) > 0 then
    Result := SuppressibleMsgBox(CustomMessage('StopAgents'), mbConfirmation, MB_YESNO, IDYES) = IDYES;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Attempt: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  // Until Windows has let go of their files, ten seconds at most.
  for Attempt := 1 to 20 do
  begin
    if ProgramProcesses(True) = 0 then Break;
    Sleep(500);
  end;
  RemoveReplaced(ExpandConstant('{app}'));
end;
