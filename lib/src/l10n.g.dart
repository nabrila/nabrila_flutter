// GENERATED CODE - DO NOT MODIFY BY HAND.
// Source: packages/sdk-strings/*.json. Regenerate with `node scripts/gen-sdk-strings.mjs`.

/// The getters of every string of the capture flow.
mixin NabrilaStringGetters {
  String string(String key);

  String get reportBug => string('reportBug');
  String get notePlaceholder => string('notePlaceholder');
  String get nativeWarning => string('nativeWarning');
  String get pen => string('pen');
  String get hide => string('hide');
  String get undo => string('undo');
  String get cancel => string('cancel');
  String get send => string('send');
  String get sending => string('sending');
  String get linkReady => string('linkReady');
  String get linkCopiedAuto => string('linkCopiedAuto');
  String get linkWarning => string('linkWarning');
  String get copy => string('copy');
  String get copied => string('copied');
  String get share => string('share');
  String get close => string('close');
  String get retry => string('retry');
  String get keyCustodyFailed => string('keyCustodyFailed');
  String get captureFailed => string('captureFailed');
  String get errInvalidKey => string('errInvalidKey');
  String get errSuspended => string('errSuspended');
  String get errTooLarge => string('errTooLarge');
  String get errQuota => string('errQuota');
  String get errPlanLimit => string('errPlanLimit');
  String get errQuotaSaved => string('errQuotaSaved');
  String get errPlanLimitSaved => string('errPlanLimitSaved');
  String get errRateLimited => string('errRateLimited');
  String get errBadEnvelope => string('errBadEnvelope');
  String get errNetwork => string('errNetwork');
  String get errServer => string('errServer');
  String get errDrawing => string('errDrawing');
  String get editAgain => string('editAgain');
  String get savedForLater => string('savedForLater');
  String get deliveredLater => string('deliveredLater');
  String get floatingButton => string('floatingButton');
  String get kindBug => string('kindBug');
  String get kindVisual => string('kindVisual');
  String get kindData => string('kindData');
  String get kindSuggestion => string('kindSuggestion');
  String get point => string('point');
  String get pointMarked => string('pointMarked');
  String get clearPoint => string('clearPoint');
  String get nativeView => string('nativeView');
  String get included => string('included');
  String get includedScreenshot => string('includedScreenshot');
  String get includedReplay => string('includedReplay');
  String get includedEvents => string('includedEvents');
  String get includedBodies => string('includedBodies');
  String get includedNoBodies => string('includedNoBodies');
  String get includedContext => string('includedContext');
  String get includedDevice => string('includedDevice');
  String get includedEncrypted => string('includedEncrypted');
  String get next => string('next');
  String get back => string('back');
  String get done => string('done');
  String get zoomHint => string('zoomHint');
  String get seeDetails => string('seeDetails');
  String get editDrawing => string('editDrawing');
  String get sendsScreenshot => string('sendsScreenshot');
  String get sendsReplay => string('sendsReplay');
  String get sendsEvents => string('sendsEvents');
  String get sendsDevice => string('sendsDevice');
  String get sendsEncrypted => string('sendsEncrypted');
  String get discardTitle => string('discardTitle');
  String get discardBody => string('discardBody');
  String get keepEditing => string('keepEditing');
  String get discard => string('discard');
  String get tapOne => string('tapOne');
  String get tapMany => string('tapMany');
  String get screenOne => string('screenOne');
  String get screenMany => string('screenMany');
  String get changeOne => string('changeOne');
  String get changeMany => string('changeMany');
  String get callOne => string('callOne');
  String get callMany => string('callMany');
  String get requestOne => string('requestOne');
  String get requestMany => string('requestMany');
  String get logOne => string('logOne');
  String get logMany => string('logMany');
  String get listThree => string('listThree');
  String get listFour => string('listFour');
}

const Map<String, Map<String, String>> nabrilaCatalog = {
  'en': nabrilaStringsEn,
  'es': nabrilaStringsEs,
  'pt': nabrilaStringsPt,
};

const Map<String, String> nabrilaStringsEn = {
  'reportBug': 'Report',
  'notePlaceholder': 'What went wrong? (optional)',
  'nativeWarning': 'Maps, web views and video players are native views: the screenshot marks them, and they can look blank or old. The system keyboard never shows.',
  'pen': 'Draw',
  'hide': 'Hide',
  'undo': 'Undo',
  'cancel': 'Cancel',
  'send': 'Send',
  'sending': 'Sending…',
  'linkReady': 'Report ready',
  'linkCopiedAuto': 'The link is on your clipboard.',
  'linkWarning': 'Anyone with this full link can open the report. Share it only where you trust.',
  'copy': 'Copy link',
  'copied': 'Link copied',
  'share': 'Share',
  'close': 'Close',
  'retry': 'Try again',
  'keyCustodyFailed':
      'The link works, but your team inbox could not store the key.',
  'captureFailed': 'The screen could not be captured.',
  'errInvalidKey': 'This build has an invalid Nabrila key.',
  'errSuspended': 'This Nabrila account is suspended.',
  'errTooLarge': 'The report is too large to send.',
  'errQuota': 'This app reached its monthly report limit. Ask your team to check their Nabrila plan.',
  'errPlanLimit': 'This app is no longer covered by your team\'s Nabrila plan, which now allows fewer apps. Ask your team to check it.',
  'errQuotaSaved': 'This app reached its monthly report limit. Your report is saved on this phone and will be sent on its own when the limit renews at the start of next month, or sooner if your team upgrades its Nabrila plan.',
  'errPlanLimitSaved': 'This app is not covered by your team\'s Nabrila plan right now. Your report is saved on this phone and will be sent on its own if your team brings the app back into its plan within the next 35 days.',
  'errRateLimited': 'Too many reports in a short time. Try again in a minute.',
  'errBadEnvelope': 'The server rejected the report.',
  'errNetwork': 'No connection. Check your network and try again.',
  'errServer': 'Something went wrong on the server. Try again later.',
  'errDrawing': 'Your drawings could not be added to the screenshot, so nothing was sent.',
  'editAgain': 'Back to editing',
  'savedForLater': 'Your report is saved on this phone and will be sent on its own as soon as it can. You will see the link here when it goes out.',
  'deliveredLater': 'A saved report was sent.',
  'floatingButton': 'Report a bug',
  'kindBug': 'Something fails',
  'kindVisual': 'Looks wrong',
  'kindData': 'Wrong data',
  'kindSuggestion': 'Idea',
  'point': 'Point',
  'pointMarked': 'Spot marked',
  'clearPoint': 'Remove the mark',
  'nativeView': 'Native view · may differ',
  'included': 'What gets sent',
  'includedScreenshot': 'This screenshot, with your drawings. The zones the app marks as private are covered.',
  'includedReplay':
      'The last {n} s on screen, with text fields and private zones covered.',
  'includedEvents': '{taps} taps, {screens} screen changes, {requests} network requests and {logs} log lines.',
  'includedBodies': 'Requests keep their headers and bodies, with passwords, tokens and cookies replaced by [REDACTED].',
  'includedNoBodies': 'Requests go without headers or bodies: method, address without secrets, status and time.',
  'includedContext': 'Data from the app: {keys}.',
  'includedDevice': 'App version, system, screen size and language.',
  'includedEncrypted':
      'Everything is encrypted on this phone before it leaves.',
  'next': 'Next',
  'back': 'Back',
  'done': 'Done',
  'zoomHint': 'Two fingers to zoom',
  'seeDetails': 'See details',
  'editDrawing': 'Edit the marks',
  'sendsScreenshot': 'This screenshot, with your marks',
  'sendsReplay': 'Video of the last {n} s, with text covered',
  'sendsEvents': '{taps} taps, {screens} screens and {requests} server calls',
  'sendsDevice': 'App version, system and language',
  'sendsEncrypted': 'Encrypted on this phone before it leaves',
  'discardTitle': 'Discard the report?',
  'discardBody': 'What you drew and wrote will be lost.',
  'keepEditing': 'Keep editing',
  'discard': 'Discard',
  'tapOne': '1 tap',
  'tapMany': '{n} taps',
  'screenOne': '1 screen',
  'screenMany': '{n} screens',
  'changeOne': '1 screen change',
  'changeMany': '{n} screen changes',
  'callOne': '1 server call',
  'callMany': '{n} server calls',
  'requestOne': '1 network request',
  'requestMany': '{n} network requests',
  'logOne': '1 log line',
  'logMany': '{n} log lines',
  'listThree': '{a}, {b} and {c}',
  'listFour': '{a}, {b}, {c} and {d}',
};

const Map<String, String> nabrilaStringsEs = {
  'reportBug': 'Reportar',
  'notePlaceholder': '¿Qué salió mal? (opcional)',
  'nativeWarning': 'Los mapas, las vistas web y los reproductores de video son vistas nativas: la captura las marca y pueden verse en blanco o viejas. El teclado del sistema nunca sale.',
  'pen': 'Dibujar',
  'hide': 'Tapar',
  'undo': 'Deshacer',
  'cancel': 'Cancelar',
  'send': 'Enviar',
  'sending': 'Enviando…',
  'linkReady': 'Reporte listo',
  'linkCopiedAuto': 'El enlace ya está en tu portapapeles.',
  'linkWarning': 'Quien tenga este enlace completo puede abrir el reporte. Compártelo solo donde confíes.',
  'copy': 'Copiar enlace',
  'copied': 'Enlace copiado',
  'share': 'Compartir',
  'close': 'Cerrar',
  'retry': 'Reintentar',
  'keyCustodyFailed': 'El enlace funciona, pero la bandeja de tu equipo no pudo guardar la llave.',
  'captureFailed': 'No se pudo capturar la pantalla.',
  'errInvalidKey': 'Esta compilación tiene una clave de Nabrila inválida.',
  'errSuspended': 'Esta cuenta de Nabrila está suspendida.',
  'errTooLarge': 'El reporte es demasiado grande para enviarlo.',
  'errQuota': 'Esta app alcanzó su límite mensual de reportes. Pide a tu equipo que revise su plan de Nabrila.',
  'errPlanLimit': 'Esta app quedó fuera del plan de Nabrila de tu equipo, que ahora admite menos apps. Pide a tu equipo que lo revise.',
  'errQuotaSaved': 'Esta app alcanzó su límite mensual de reportes. Tu reporte quedó guardado en este teléfono y se enviará solo cuando el límite se renueve a inicios del próximo mes, o antes si tu equipo amplía su plan de Nabrila.',
  'errPlanLimitSaved': 'Esta app está fuera del plan de Nabrila de tu equipo por ahora. Tu reporte quedó guardado en este teléfono y se enviará solo si tu equipo vuelve a incluir la app en su plan en los próximos 35 días.',
  'errRateLimited':
      'Demasiados reportes en poco tiempo. Inténtalo de nuevo en un minuto.',
  'errBadEnvelope': 'El servidor rechazó el reporte.',
  'errNetwork': 'Sin conexión. Revisa tu red e inténtalo de nuevo.',
  'errServer': 'Algo falló en el servidor. Inténtalo más tarde.',
  'errDrawing': 'No se pudieron agregar tus marcas a la captura, así que no se envió nada.',
  'editAgain': 'Volver a editar',
  'savedForLater': 'Tu reporte quedó guardado en este teléfono y se enviará solo apenas se pueda. Verás el enlace aquí cuando salga.',
  'deliveredLater': 'Se envió un reporte que estaba guardado.',
  'floatingButton': 'Reportar un error',
  'kindBug': 'Algo falla',
  'kindVisual': 'Se ve mal',
  'kindData': 'Dato incorrecto',
  'kindSuggestion': 'Idea',
  'point': 'Señalar',
  'pointMarked': 'Punto marcado',
  'clearPoint': 'Quitar la marca',
  'nativeView': 'Vista nativa · puede diferir',
  'included': 'Qué se envía',
  'includedScreenshot': 'Esta captura, con lo que dibujaste. Las zonas que la app marca como privadas salen tapadas.',
  'includedReplay': 'Los últimos {n} s en pantalla, con los campos de texto y las zonas privadas tapados.',
  'includedEvents': '{taps} toques, {screens} cambios de pantalla, {requests} solicitudes de red y {logs} líneas de registro.',
  'includedBodies': 'Las solicitudes llevan cabeceras y cuerpos, con contraseñas, tokens y cookies cambiados por [REDACTED].',
  'includedNoBodies': 'Las solicitudes van sin cabeceras ni cuerpos: método, dirección sin secretos, estado y tiempo.',
  'includedContext': 'Datos de la app: {keys}.',
  'includedDevice': 'Versión de la app, sistema, tamaño de pantalla e idioma.',
  'includedEncrypted': 'Todo se cifra en este teléfono antes de salir.',
  'next': 'Siguiente',
  'back': 'Volver',
  'done': 'Listo',
  'zoomHint': 'Dos dedos para acercar',
  'seeDetails': 'Ver detalle',
  'editDrawing': 'Editar las marcas',
  'sendsScreenshot': 'Esta captura, con tus marcas',
  'sendsReplay': 'Video de los últimos {n} s, con el texto tapado',
  'sendsEvents':
      '{taps} toques, {screens} pantallas y {requests} llamadas al servidor',
  'sendsDevice': 'Versión de la app, sistema e idioma',
  'sendsEncrypted': 'Se cifra en este teléfono antes de salir',
  'discardTitle': '¿Descartar el reporte?',
  'discardBody': 'Se pierde lo que dibujaste y escribiste.',
  'keepEditing': 'Seguir editando',
  'discard': 'Descartar',
  'tapOne': '1 toque',
  'tapMany': '{n} toques',
  'screenOne': '1 pantalla',
  'screenMany': '{n} pantallas',
  'changeOne': '1 cambio de pantalla',
  'changeMany': '{n} cambios de pantalla',
  'callOne': '1 llamada al servidor',
  'callMany': '{n} llamadas al servidor',
  'requestOne': '1 solicitud de red',
  'requestMany': '{n} solicitudes de red',
  'logOne': '1 línea de registro',
  'logMany': '{n} líneas de registro',
  'listThree': '{a}, {b} y {c}',
  'listFour': '{a}, {b}, {c} y {d}',
};

const Map<String, String> nabrilaStringsPt = {
  'reportBug': 'Reportar',
  'notePlaceholder': 'O que deu errado? (opcional)',
  'nativeWarning': 'Mapas, web views e players de vídeo são views nativas: a captura as marca e elas podem aparecer em branco ou antigas. O teclado do sistema nunca aparece.',
  'pen': 'Desenhar',
  'hide': 'Cobrir',
  'undo': 'Desfazer',
  'cancel': 'Cancelar',
  'send': 'Enviar',
  'sending': 'Enviando…',
  'linkReady': 'Relatório pronto',
  'linkCopiedAuto': 'O link já está na sua área de transferência.',
  'linkWarning': 'Quem tiver este link completo pode abrir o relatório. Compartilhe só onde você confia.',
  'copy': 'Copiar link',
  'copied': 'Link copiado',
  'share': 'Compartilhar',
  'close': 'Fechar',
  'retry': 'Tentar de novo',
  'keyCustodyFailed': 'O link funciona, mas a caixa de entrada da equipe não conseguiu guardar a chave.',
  'captureFailed': 'Não foi possível capturar a tela.',
  'errInvalidKey': 'Este build tem uma chave do Nabrila inválida.',
  'errSuspended': 'Esta conta do Nabrila está suspensa.',
  'errTooLarge': 'O relatório é grande demais para ser enviado.',
  'errQuota': 'Este app atingiu o limite mensal de relatórios. Peça à equipe para revisar o plano do Nabrila.',
  'errPlanLimit': 'Este app ficou fora do plano do Nabrila da sua equipe, que agora permite menos apps. Peça à equipe para revisá-lo.',
  'errQuotaSaved': 'Este app atingiu o limite mensal de relatórios. Seu relatório ficou salvo neste celular e será enviado sozinho quando o limite for renovado no início do próximo mês, ou antes se a sua equipe ampliar o plano do Nabrila.',
  'errPlanLimitSaved': 'Este app está fora do plano do Nabrila da sua equipe por enquanto. Seu relatório ficou salvo neste celular e será enviado sozinho se a sua equipe voltar a incluir o app no plano nos próximos 35 dias.',
  'errRateLimited':
      'Relatórios demais em pouco tempo. Tente de novo em um minuto.',
  'errBadEnvelope': 'O servidor rejeitou o relatório.',
  'errNetwork': 'Sem conexão. Verifique sua rede e tente de novo.',
  'errServer': 'Algo deu errado no servidor. Tente mais tarde.',
  'errDrawing': 'Não foi possível adicionar suas marcas à captura, então nada foi enviado.',
  'editAgain': 'Voltar a editar',
  'savedForLater': 'Seu relatório ficou salvo neste celular e será enviado sozinho assim que possível. Você verá o link aqui quando ele sair.',
  'deliveredLater': 'Um relatório salvo foi enviado.',
  'floatingButton': 'Reportar um bug',
  'kindBug': 'Algo falha',
  'kindVisual': 'Aparece errado',
  'kindData': 'Dado errado',
  'kindSuggestion': 'Ideia',
  'point': 'Apontar',
  'pointMarked': 'Ponto marcado',
  'clearPoint': 'Tirar a marca',
  'nativeView': 'View nativa · pode diferir',
  'included': 'O que é enviado',
  'includedScreenshot': 'Esta captura, com seus desenhos. As áreas que o app marca como privadas saem cobertas.',
  'includedReplay': 'Os últimos {n} s na tela, com campos de texto e áreas privadas cobertos.',
  'includedEvents': '{taps} toques, {screens} trocas de tela, {requests} requisições de rede e {logs} linhas de log.',
  'includedBodies': 'As requisições levam cabeçalhos e corpos, com senhas, tokens e cookies trocados por [REDACTED].',
  'includedNoBodies': 'As requisições vão sem cabeçalhos nem corpos: método, endereço sem segredos, status e tempo.',
  'includedContext': 'Dados do app: {keys}.',
  'includedDevice': 'Versão do app, sistema, tamanho da tela e idioma.',
  'includedEncrypted': 'Tudo é criptografado neste celular antes de sair.',
  'next': 'Avançar',
  'back': 'Voltar',
  'done': 'Pronto',
  'zoomHint': 'Dois dedos para ampliar',
  'seeDetails': 'Ver detalhes',
  'editDrawing': 'Editar as marcas',
  'sendsScreenshot': 'Esta captura, com suas marcas',
  'sendsReplay': 'Vídeo dos últimos {n} s, com o texto coberto',
  'sendsEvents':
      '{taps} toques, {screens} telas e {requests} chamadas ao servidor',
  'sendsDevice': 'Versão do app, sistema e idioma',
  'sendsEncrypted': 'Criptografado neste celular antes de sair',
  'discardTitle': 'Descartar o relatório?',
  'discardBody': 'O que você desenhou e escreveu será perdido.',
  'keepEditing': 'Continuar editando',
  'discard': 'Descartar',
  'tapOne': '1 toque',
  'tapMany': '{n} toques',
  'screenOne': '1 tela',
  'screenMany': '{n} telas',
  'changeOne': '1 troca de tela',
  'changeMany': '{n} trocas de tela',
  'callOne': '1 chamada ao servidor',
  'callMany': '{n} chamadas ao servidor',
  'requestOne': '1 requisição de rede',
  'requestMany': '{n} requisições de rede',
  'logOne': '1 linha de log',
  'logMany': '{n} linhas de log',
  'listThree': '{a}, {b} e {c}',
  'listFour': '{a}, {b}, {c} e {d}',
};
