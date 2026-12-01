# Contexto del proyecto para Claude Code

Extensión AL **Revo TPV Integration** (publisher Ceroone) para **Grupo Olé**: integra el TPV Revo con Business Central y
sustituye al Laravel `RevoBusinessCentralGrupoOle`. Responsable técnico: Omar Carreño (Ceroone). Interlocutor con el
cliente: **Luis Huapaya** (Ceroone). Detalle técnico y estructura: [README.md](README.md).

## Reglas de trabajo (acordadas con el usuario)

- **El usuario publica él mismo.** Claude compila y deja el `.app`; no publica ni escribe en BC. Lecturas de BC solo con su permiso.
- **Confirmar antes de cada commit/push** al repo `github.com/Ceroone-Technology/RevoIntegration-AL`: resumir archivos y mensaje y esperar OK.
- **Paso a paso y con evidencias**: en el despliegue se avanza un paso cada vez, con capturas del usuario, y cada paso se anota en el registro (ver abajo) con la **hora real del sistema** (no estimada).
- **Registro del despliegue: actualizar SIEMPRE Word y HTML** a la vez tras cada cambio (ver «Registro del paso a producción»).
- Subir versión en `app.json` en cada entrega. Probar siempre primero en el sandbox; producción solo por el paso a paso.
- **Credenciales**: el Excel de mapeos del cliente (`MapeoRevoToBusinessCentral.xlsx`, hoja SOCIEDADES) contiene tokens de Revo en claro. Nunca copiarlos a código, docs, chat ni commits. En BC se guardan cifrados (IsolatedStorage) y el usuario los teclea.
- Tono: español, directo, con recomendación clara.

## Entornos

| Entorno | Uso |
|---|---|
| Tenant `28bc6d77-52ea-4888-ac5e-1eacec3be425`, empresa «Grupo Olé» (GRUPO OLE RESTAURACION, S.L.) | Mismo tenant para todo |
| Sandbox **Development_20260421** (copia de producción del 18/04/2026) | Pruebas y publicación con Ctrl+F5 (`.vscode/launch.json`) |
| **Production** | Solo instalación por `.app` (Administración de extensiones) y el paso a paso |

## Estado a 01/12/2026

- **1.0.31.0 probada en el sandbox**: columna Estado cobro en Facturas Revo y vista «Registradas con cobros sin registrar»; FindOwnLine (la línea en blanco 10000 que deja BC ya no se toma por la del cobro). 1.0.30.0 en Production desde las 22:44; las 9 facturas de Cebrian sin línea ya cobradas.
- **1.0.30.0 probada en el sandbox**: Rehacer cobros (y el volcado) rehace un cobro cuya línea se borró del diario solo si la factura sigue sin cobrar (pendiente por el total, sin cobros Revo registrados y sin movimientos de cliente con la factura en Nº documento externo). Pendiente de instalar en Production para las 9 facturas de Cebrian (CCAS-000097276, 097719, 097720, 097724, 097725, 097727–097730).
- Cebrian (CCA) volcada del 06 al 30/11 con la 1.0.29.0. Pendiente: 05/11, Cheerfy (CCAS-000097569) y 2 facturas de 0 € (Forzar subida).
- **1.0.29.0 compilada y probada en el sandbox (GAL 04–07/08/2026), pendiente de instalar en producción** (Production y Olé y Amigos). Pablo dio el OK el 01/12 para «volcar todo» y cerrar noviembre.
- Novedades: **Volcar en segundo plano** (Facturas Revo y ficha del centro; cola de proyectos `MODE=VOLCAR;CENTER;DATE;TO`, máx. 31 días): por día registra lo que cuadra, rehace solo los cobros que lo necesitan y los registra; línea «Volcado» en el Registro de sincronizaciones. Abonos sin la pregunta de Nº factura corregida. Reembolso de abono con pasarela sin serie (se omite `CheckSalesDocNoIsNotUsed` solo para esa línea). Propina en cobro de 0 €. Cobro anulado tras registrar → Pendiente (Actualizar estados), efecto con sufijo -2. Descripción «Abono …» en cobros de abonos. Cobros no registrados en el volcado: motivo en el cobro y en Incidencias pagos.
- Antes de volcar en producción, por empresa: propinas (cuenta y -VISA), quitar DIAG-CBRO de las secciones de COBROS, revisar el mapeo de **Crédito** (en el sandbox frena las facturas pagadas con Crédito). Orden: Cebrian primero. Tiempo: 3,5–7 min por centro y día.

## Estado a 17/11/2026

- **1.0.27.0 compilada, pendiente de probar en el sandbox e instalar**: botón **Registrar cobros** en Facturas Revo (codeunit `Revo Payment Poster`: registra solo las líneas de cobro de las facturas ya registradas, sección por sección, filtrando por Nº documento externo), estado de cobro **Registrado** (también lo marca *Actualizar estados* si se registró a mano; *Rehacer cobros* no toca facturas con cobros registrados), descripción del pago «Factura <nº> - <método> (<caja>)» (pedido de Pablo) y bloqueo de la sección al numerar líneas (H4).
- **Prueba del nº de documento en Cebrian (en curso)**: CATARJETA sin serie DIAG-CBRO desde el 17/11 (~17:00 Lima); CCAS-000097765 con cobros rehechos (Nº documento = nº de factura) y factura registrada; falta registrar su cobro y decidir si se vuelve a poner la serie. El Laravel ponía como Nº documento el id interno de cada cobro (916603…), no el nº de factura.

## Estado a 15/11/2026

- Versión **1.0.26.0** en **producción** (PTE, 15/11). Historial: 1.0.18.0 el 05/11 · 1.0.19.0–1.0.23.0 el 07/11 · 1.0.24.0 el 12/11 23:54 Lima · 1.0.25.0 el 13/11 · 1.0.26.0 el 15/11.
- **12 centros en 7 empresas** (los que procesaba el Laravel, ya detenido): Grupo Olé (GAL, GOL, GVI), Duffy (DBU), La Candelaria (CCF), Cebrian (CCA), Ibérica Stadium (SCA), Zurolé (ZCA, ZSM), Rosviple (RLA, ROL, ROZ). Fase 0 (espejo) y fase 1 (borradores) hechas en todos; facturas creadas en borrador y cobros en el diario sin registrar.
- **Tareas diarias** a la hora del Laravel, escalonadas 5 min (hora Madrid = Lima + 6 h): Grupo Olé 05:55 · Duffy 06:00 · La Candelaria 06:05 · Cebrian 06:10 · Ibérica 06:15 · Zurolé 06:20 · Rosviple 06:25. **Nunca dos relanzamientos a la vez** con secciones compartidas (H4).
- **Clientes pasarela** (reuniones con Luis del 12/11): por centro y método con cuenta en TESORERIAS (VISA, RESTAURANTE, SODEXO, GOURMET, MARCHANDO, UBER, GLOVO, VOLVEREMOS, COVER, IMPAGADO) un grupo registro cliente y un cliente `PAS-<centro>-<método>` (Cta. clientes = Cta. efectos = 4412xxN / 4415xx1, NAC/NAC, CON, forma de pago **EFECTO**) y su mapeo. 120 en total, aplicados con `config/REVO-PAS-<EMPRESA>.rapidstart` (generados con `scripts/build_rapidstart_gateways.py`). Sin pasarela: Transferencia, Crédito, Bizum (Omitir), Efectivo y Glovo efectivo (pendiente de Luis) y Propinas (sin cuenta).
- **1.0.25.0**: la línea de la pasarela es de tipo **Efecto** (lo pidió Luis; la 1.0.24.0 la hacía Factura), queda en Cartera. **1.0.26.0**: Nº efecto = nº de movimiento del cobro Revo (con 1, 2… BC daba «Ya existe efecto G02001/1», porque la sección repite el Nº documento, H6). Probado en el sandbox con GALS-000224819 (efecto en Cartera, 4412890 debe). Botón **Rehacer cobros** (Facturas Revo): rehace los cobros sin registrar con la configuración actual.
- **Prueba de Luis hecha (15/11)**: 10 facturas de Cebrian Actur registradas con sus cobros (1 rectificativa, 1 completa con NIF, efectivo, tarjeta, Glovo, Uber, Volveremos); 9 efectos en Cartera. El cliente las revisa el lunes 16/11. Registrar cobros siempre por sección, filtrando por *Nº documento externo* (el Nº documento se repite, H2) y con vista previa.
- **Siguiente**: Rehacer cobros en bloque de todos los cobros sin registrar del 05/11 al 15/11 en los 12 centros (los del 13–15/11 llevan efecto 1/2 y chocarían); fase 2 (registro automático) con el OK de Luis.
- Reglas aprendidas: no vaciar días con documentos creados por la integración; en el sandbox la app está publicada como **Dev** (publicar con VS Code: cargar el `.app` da AVS0109); en producción es PTE (cargar el `.app`). En Duffy la serie de contactos CONT estaba desfasada (corregido a CONT11281 el 13/11).

## Acceso de Claude a BC (MCP, solo lectura)

- Servidores MCP oficiales de BC en [.mcp.json](.mcp.json), configuración **CLAUDE-LECTURA**: uno por empresa de producción (`bc-grupoole`, `bc-duffy`, `bc-lacandelaria`, `bc-cebrian`, `bc-iberica`, `bc-zurole`, `bc-rosviple`) y `bc-sandbox` (Development_20260421, Grupo Olé).
- App de Entra «BC MCP - Claude (Ceroone)» en el inquilino RALSA98 SL (= tenant de BC), Id. de cliente `e908fd12-4885-4e50-8e8e-a6e9e03ded81`, redirect `http://localhost:33418/callback`, permiso delegado Financials.ReadWrite.All con consentimiento de administrador, sin secreto.
- En BC (página 8350, en cada empresa y en el sandbox) CLAUDE-LECTURA está activa, no predeterminada, con **Desbloquear herramientas de edición = No**, modo dinámico y *Data Query Tools*. Herramientas útiles: `bc_data_find_tables`, `bc_data_get_table_schema`, `bc_data_query` (consultas AL de solo lectura; tablas Revo 50400–50415).
- En una máquina nueva: abrir Claude Code en el repo, aprobar los servidores `bc-*` y `/mcp` → Authenticate (en cada uno) con **ceroone@gruporalsa.com**. El token queda en cada máquina, no en el repo.
- Aunque el acceso es de solo lectura, las lecturas de BC siguen siendo **con permiso del usuario**. Nunca escribir en BC.

### Pendiente de decidir con Luis

1. Producto de la línea de ajuste para tickets a 0 sin líneas (P1).
2. Líneas al 0 % de IVA: ¿IVA0 o NO SUJETO (SII)?; letra O (offline): ¿serie propia o la S?
3. H2: la serie DIAG-CBRO repite el nº de documento en los cobros de una sección.
4. Efectivo con pasarela o no; Propinas sin cuenta.
5. Cuentas de Cartera de los grupos pasarela (descontados, en gestión de cobro, impagados): vacías; solo hacen falta si los efectos se remesan o descuentan.
6. Activar registro automático (fase 2).

Ver la lista completa (P1–P10) en el registro.

## Registro del paso a producción

- Documento vivo (Claude Docs): https://claude.ai/artifact/Nw4bHHyDGupC4jCQ6XyriL — tablas por fase con fecha/hora, responsable, estado (Pendiente / En curso / Hecho / No aplica) y resultado; secciones «Pendiente de decidir con Luis» e «Incidencias y decisiones».
- Copia local: `docs/registro/registro.md` (fuente, se mantiene igual que el documento) → `docs/Registro del paso a produccion - Integracion Revo BC (GAL).html` y `.docx`.
- Al marcar un paso: actualizar el documento de Claude Docs **y** `registro.md` con el mismo texto, y regenerar:
  - macOS: `sh docs/registro/exportar.sh` (python3 + `textutil`)
  - Windows: `.\docs\registro\exportar.ps1` (python + Word)

## Otros documentos

| Documento | Dónde |
|---|---|
| Guía «Pruebas en producción» (paso a paso por fases) | Claude Docs https://claude.ai/artifact/TnFit47uye7NpkzTZH8DmH · `docs/Pruebas en produccion - Integracion Revo BC.*` |
| Resultados de pruebas en el sandbox (T1–T25, hallazgos H1/H2) | Pestaña del doc anterior · `docs/Resultados de pruebas Sambox - Integracion Revo BC.*` |
| Manual de usuario | Claude Docs https://claude.ai/artifact/LMKYJvndW46vmxe1hNMju1 · `docs/manual-usuario-revo-bc.html` |

## Compilar

- **macOS**: la extensión AL 18.x no trae `alc` nativo para darwin, pero `alc.dll` se ejecuta con el .NET que instala VS Code:
  `"$HOME/Library/Application Support/Code/User/globalStorage/ms-dotnettools.vscode-dotnet-runtime/.dotnet/10.0.15~arm64~aspnetcore/dotnet" ~/.vscode/extensions/ms-dynamics-smb.al-*/bin/alc.dll /project:"$PWD" /packagecachepath:"$PWD/.alpackages" /out:"$PWD/Ceroone_Revo TPV Integration_<versión>.app"`
  (o desde VS Code con **AL: Package**). Sandbox: **Ejecutar → Ejecutar sin depuración** (publica como Dev). Producción: el usuario carga el `.app` en Administración de extensiones.
- **Windows**: `alc.exe` en `%USERPROFILE%\.vscode\extensions\ms-dynamics-smb.al-*\bin\win32\`:
  `alc /project:"$PWD" /packagecachepath:"$PWD/.alpackages" /out:"$PWD/Ceroone_Revo TPV Integration_<versión>.app"`
- `.alpackages` no está en el repo: en una máquina nueva, *AL: Download symbols* desde VS Code (sandbox) o `pwsh ./scripts/Get-Symbols.ps1`.

## Decisiones técnicas que conviene recordar

- La integración crea facturas/abonos en borrador con nº = nº de Revo y los registra solo si cuadran con Revo (importe y líneas); si no, *Forzar registro* tras revisión.
- Cobros: líneas de diario sin registrar en COBROS/ALM…; con *Cliente pasarela*, dos líneas con el mismo nº de documento (BC no admite cliente contra cliente en una línea): Pago al cliente que liquida la factura y **Efecto** al cliente pasarela (Nº efecto = nº de movimiento del cobro Revo, forma de pago del cliente pasarela, que debe crear efectos; BC España lo lleva a la *Cta. efectos* del grupo). Devoluciones: Abono a la pasarela.
- Cobro negativo en una factura (cambio devuelto con otro método, H5): línea positiva sin tipo ni liquidación.
- Facturas sin cobros (a 0, invitaciones): forma de pago del centro sin contrapartida (ALMEFECTIV). Forma de pago con contrapartida → cobraría dos veces.
- Borrar un borrador (botón o página de BC) quita antes el nº de registro para que BC no cree el documento vacío (H1); la factura vuelve a Pendiente y se recrea con el mismo nº.
- Tickets a 0 sin líneas: se suben y registran solos con línea de ajuste a 0. Sin líneas con importe: *Forzar subida* con línea de ajuste hasta el total.
- Documentos ya existentes en BC (Laravel o manuales, por nº o *Nº documento externo*) se enlazan como preexistentes y sus cobros se omiten.
- El paquete RapidStart debe exportarse con **Excluir tablas de configuración = Sí**; si no, arrastra tablas 86xx de BC.
