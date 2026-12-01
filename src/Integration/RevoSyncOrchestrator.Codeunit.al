/// <summary>
/// Orquesta importación -> documentos -> pagos por centro, con aislamiento de errores:
/// cada día/centro, cada factura y cada pago se ejecutan en su propio Codeunit.Run tras Commit,
/// de modo que un error solo revierte ese elemento y queda en el log.
/// </summary>
codeunit 50408 "Revo Sync Orchestrator"
{
    var
        RevoSetup: Record "Revo Setup";
        ErrorLogger: Codeunit "Revo Error Logger";
        SyncLogger: Codeunit "Revo Sync Logger";
        DailyJobDescriptionTxt: Label 'Revo: sincronización diaria facturas y pagos';
        RelaunchJobDescriptionTxt: Label 'Revo: relanzar %1 %2', Comment = '%1 = centro, %2 = fecha';
        DailyJobExistsMsg: Label 'Ya existe una tarea diaria de Revo en la cola de esta empresa.';
        DailyJobCreatedMsg: Label 'Tarea diaria de Revo creada en la cola de proyectos.';
        DateRequiredErr: Label 'Indique la fecha a relanzar.';
        RelaunchQueuedMsg: Label 'Relanzamiento encolado (centro: %1, fecha: %2). Revise el log al terminar.', Comment = '%1 = centro, %2 = fecha';
        RelaunchRangeQueuedMsg: Label 'Relanzamiento encolado (centro: %1, del %2 al %3, %4 días). Los días se procesan de uno en uno; revise el log al terminar.', Comment = '%1 = centro, %2 = desde, %3 = hasta, %4 = nº días';
        RelaunchRangeJobDescriptionTxt: Label 'Revo: relanzar %1 %2..%3', Comment = '%1 = centro, %2 = desde, %3 = hasta';
        InvalidRangeErr: Label 'La fecha hasta (%1) no puede ser anterior a la fecha desde (%2).', Comment = '%1 = hasta, %2 = desde';
        RangeTooLongErr: Label 'El rango no puede superar %1 días para no saturar la API de Revo. Ha indicado %2.', Comment = '%1 = máximo, %2 = días indicados';
        ToDateParamTok: Label 'TO', Locked = true;
        PostErrorTxt: Label 'BC dio error al registrar: %1', Comment = '%1 = error de registro';
        NoErrorTextTxt: Label 'BC no devolvió el mensaje (origen: %1). Ver detalle en el log de errores.', Comment = '%1 = primera línea de la pila';
        NothingToDeleteErr: Label 'No hay facturas Revo en la vista actual.';
        DeleteStagingQst: Label 'Se borrarán de la tabla intermedia las %1 facturas Revo de la vista actual (según los filtros), con sus líneas, pagos y errores. No se borra la configuración ni nada de BC (borradores, facturas registradas, diarios). Después puede volver a importarlas con Relanzar día. ¿Continuar?', Comment = '%1 = nº facturas';
        DeleteStagingConfirmQst: Label 'Esta acción no se puede deshacer. ¿Seguro que quiere borrarlas?';
        StagingDeletedMsg: Label 'Facturas Revo borradas de la tabla intermedia: %1. La configuración se mantiene.', Comment = '%1 = nº facturas';
        MaxRelaunchDays: Integer;
        PauseBetweenDaysMs: Integer;
        CenterParamTok: Label 'CENTER', Locked = true;
        DateParamTok: Label 'DATE', Locked = true;
        IntegrationCommentTok: Label 'Metodo de pago:', Locked = true;
        RedoPaymentMissingTxt: Label '%1: el cobro %2 ya está registrado o su línea se borró del diario. No se ha tocado esta factura.', Comment = '%1 = nº factura Revo, %2 = método de pago';
        RedoForeignLineTxt: Label '%1: hay una línea suya en el diario %2/%3 que no creó la integración. No se ha tocado esta factura.', Comment = '%1 = nº factura Revo, %2 = plantilla, %3 = sección';
        ModeParamTok: Label 'MODE', Locked = true;
        BulkPostModeTok: Label 'VOLCAR', Locked = true;
        BatchWithSeriesShortTxt: Label 'Cobros sin registrar: la sección del diario tiene Nº serie (quítela para que el Nº documento sea el nº de factura).';
        PaymentsNotPostedTxt: Label 'Cobros sin registrar: BC no los registró; vea el Log de errores Revo.';
        BulkPostJobDescriptionTxt: Label 'Revo: volcar %1 %2..%3', Comment = '%1 = centro, %2 = desde, %3 = hasta';
        BulkPostQst: Label 'Se encolará el volcado del centro %1 del %2 al %3 (%4 días). Para cada día: se registran las facturas y abonos que cuadran con Revo, se rehacen los cobros sin registrar que lo necesiten (nº de documento, nº de efecto, propinas) y se registran. Lo que no cuadre queda en borrador con su motivo. ¿Continuar?', Comment = '%1 = centro, %2 = desde, %3 = hasta, %4 = nº días';
        BulkPostQueuedMsg: Label 'Volcado encolado. Se procesa en segundo plano, un día detrás de otro; el resultado de cada día queda en el Registro de sincronizaciones.';
        AllCentersTxt: Label '(todos)';
        BatchWithSeriesTxt: Label 'La sección %1/%2 tiene Nº serie (%3): sus cobros no se registran en el volcado. Quite la serie de la sección para que lleven el nº de factura y vuelva a lanzar el volcado.', Comment = '%1 = plantilla, %2 = sección, %3 = serie';

    procedure RunDailySync(CenterFilter: Text)
    var
        RevoCenter: Record "Revo Center";
        LogEntryNos: List of [Integer];
        LogEntryNo: Integer;
        FromDate: Date;
        ToDate: Date;
        ForDate: Date;
    begin
        RevoSetup.GetSetup();
        if RevoSetup."Sync Days Back" > 0 then begin
            FromDate := Today() - RevoSetup."Sync Days Back";
            ToDate := Today() - 1;
        end else begin
            FromDate := Today();
            ToDate := Today();
        end;

        RevoCenter.SetRange(Enabled, true);
        if CenterFilter <> '' then
            RevoCenter.SetFilter(Code, CenterFilter);
        if RevoCenter.FindSet() then
            repeat
                Clear(LogEntryNos);
                for ForDate := FromDate to ToDate do begin
                    LogEntryNo := SyncLogger.StartRun(RevoCenter.Code, ForDate, Enum::"Revo Sync Run Type"::Daily);
                    LogEntryNos.Add(LogEntryNo);
                    ImportDayAndLog(RevoCenter, ForDate, LogEntryNo);
                end;
                // Lo que falló en días recientes se reintenta: si alguien corrigió el dato, se procesa solo.
                RetryRecentErrors(RevoCenter.Code);
                ProcessDocuments(RevoCenter.Code, 0D);
                RefreshCenterStatuses(RevoCenter.Code);
                AutoPostDocuments(RevoCenter.Code, 0D);
                ProcessPayments(RevoCenter.Code, 0D);
                UpdateLastSync(RevoCenter.Code, ToDate);
                foreach LogEntryNo in LogEntryNos do
                    SyncLogger.FinishRun(LogEntryNo);
            until RevoCenter.Next() = 0;
    end;

    local procedure ImportDayAndLog(RevoCenter: Record "Revo Center"; ForDate: Date; LogEntryNo: Integer)
    var
        ImportError: Text;
    begin
        ImportError := ImportDay(RevoCenter, ForDate);
        if ImportError <> '' then
            SyncLogger.SetImportError(LogEntryNo, ImportError);
    end;

    local procedure RetryRecentErrors(CenterCode: Code[20])
    begin
        RevoSetup.GetSetup();
        if RevoSetup."Error Retry Days" <= 0 then
            exit;
        ResetAttempts(CenterCode, Today() - RevoSetup."Error Retry Days", Today());
    end;

    /// <summary>
    /// Relanzar día: reimporta (upsert), reinicia intentos de lo que está en error y reprocesa.
    /// No borra ni modifica documentos ya creados en BC.
    /// </summary>
    procedure RelaunchDay(CenterCode: Code[20]; ForDate: Date)
    var
        RevoCenter: Record "Revo Center";
        LogEntryNo: Integer;
    begin
        RevoCenter.SetRange(Enabled, true);
        if CenterCode <> '' then
            RevoCenter.SetRange(Code, CenterCode);
        if RevoCenter.FindSet() then
            repeat
                LogEntryNo := SyncLogger.StartRun(RevoCenter.Code, ForDate, Enum::"Revo Sync Run Type"::Relaunch);
                ImportDayAndLog(RevoCenter, ForDate, LogEntryNo);
                ResetAttempts(RevoCenter.Code, ForDate, ForDate);
                ProcessDocuments(RevoCenter.Code, ForDate);
                // Como la tarea diaria: lo ya registrado en BC (p. ej. preexistentes del Laravel) pasa a Registrado.
                RefreshCenterStatuses(RevoCenter.Code);
                AutoPostDocuments(RevoCenter.Code, ForDate);
                ProcessPayments(RevoCenter.Code, ForDate);
                SyncLogger.FinishRun(LogEntryNo);
            until RevoCenter.Next() = 0;
    end;

    /// <summary>
    /// Recalcula para las facturas filtradas si el borrador ya se registró en BC y las comprobaciones de pagos, líneas e importe BC.
    /// </summary>
    procedure RefreshStatuses(var RevoHeader: Record "Revo Invoice Header"): Integer
    var
        FilteredHeader: Record "Revo Invoice Header";
        CurrHeader: Record "Revo Invoice Header";
        PaymentPoster: Codeunit "Revo Payment Poster";
        EntryNos: List of [Integer];
        EntryNo: Integer;
        Changed: Integer;
        StatusChanged: Boolean;
        ChecksChanged: Boolean;
    begin
        // Primero los nº de movimiento: el bucle cambia Estado, que puede estar en la clave/filtro del llamador
        // (p. ej. Status = Creado) y cortar el recorrido tras la primera factura.
        FilteredHeader.CopyFilters(RevoHeader);
        FilteredHeader.SetLoadFields("Entry No.");
        if FilteredHeader.FindSet() then
            repeat
                EntryNos.Add(FilteredHeader."Entry No.");
            until FilteredHeader.Next() = 0;
        foreach EntryNo in EntryNos do begin
            CurrHeader.Get(EntryNo);
            StatusChanged := CurrHeader.ResetIfGapPlaceholder();
            if not StatusChanged then
                StatusChanged := CurrHeader.UpdatePostedStatus();
            if not StatusChanged then
                StatusChanged := CurrHeader.ResetIfDraftDeleted();
            ChecksChanged := CurrHeader.UpdateChecks();
            if StatusChanged or ChecksChanged then
                CurrHeader.Modify();
            // Cobros registrados a mano desde el diario: pasan a Registrado.
            if CurrHeader.Status = CurrHeader.Status::Posted then begin
                if PaymentPoster.MarkManuallyPosted(EntryNo) then
                    ChecksChanged := true;
                // Cobros anulados en BC (revertidos o con contraasiento): vuelven a Pendiente para generarse de nuevo.
                if PaymentPoster.ResetAnnulledPayments(EntryNo) then begin
                    ChecksChanged := true;
                    RefreshPaymentIssue(EntryNo);
                end;
            end;
            if StatusChanged or ChecksChanged then
                Changed += 1;
        end;
        exit(Changed);
    end;

    local procedure RefreshCenterStatuses(CenterCode: Code[20])
    var
        RevoHeader: Record "Revo Invoice Header";
    begin
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        RefreshStatuses(RevoHeader);
        Commit();
    end;

    /// <summary>
    /// Registra los borradores del centro (y fecha, si se indica) que cuadran con Revo, solo si está activado
    /// "Registrar automáticamente si cuadra" en Configuración Revo.
    /// </summary>
    local procedure AutoPostDocuments(CenterCode: Code[20]; OnlyDate: Date)
    var
        RevoHeader: Record "Revo Invoice Header";
    begin
        RevoSetup.GetSetup();
        if not RevoSetup."Auto-Post Matching Docs" then
            exit;
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        if OnlyDate <> 0D then
            RevoHeader.SetRange("Invoice Date", OnlyDate);
        PostMatchingHeaders(RevoHeader);
    end;

    /// <summary>
    /// Registra en BC los borradores filtrados que cuadran con Revo (importe y líneas). Los que no cuadran o fallan
    /// al registrar quedan en borrador con el motivo en "Motivo sin registrar". Devuelve el nº de registrados.
    /// </summary>
    procedure PostMatchingHeaders(var RevoHeader: Record "Revo Invoice Header") PostedCount: Integer
    var
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
        foreach EntryNo in EntryNos do
            if PostDocument(EntryNo, false) then
                PostedCount += 1;
    end;

    /// <summary>
    /// Forzar registro (decisión del usuario tras revisar): registra los borradores filtrados aunque no cuadren
    /// con Revo. No salta lo que BC exige (cuentas, forma de pago, validaciones): eso queda en "Motivo sin registrar".
    /// Deja constancia de quién forzó, cuándo y qué descuadre se ignoró.
    /// </summary>
    procedure ForcePostHeaders(var RevoHeader: Record "Revo Invoice Header") PostedCount: Integer
    var
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
        foreach EntryNo in EntryNos do
            if PostDocument(EntryNo, true) then
                PostedCount += 1;
    end;

    /// <summary>
    /// Forzar subida (decisión del usuario): crea en BC el borrador de las facturas filtradas que están excluidas
    /// (p. ej. invitaciones) o en error por líneas que no llegaron de Revo (con línea de ajuste hasta el total).
    /// A partir de ahí siguen el circuito normal: se registran si cuadran o se fuerza su registro.
    /// </summary>
    procedure ForceUploadHeaders(var RevoHeader: Record "Revo Invoice Header") UploadedCount: Integer
    var
        ForcedHeader: Record "Revo Invoice Header";
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        GetForceUploadable(RevoHeader, EntryNos);
        foreach EntryNo in EntryNos do begin
            ForcedHeader.Get(EntryNo);
            ForcedHeader."Forced Upload" := true;
            ForcedHeader."Upload Forced By" := CopyStr(UserId(), 1, MaxStrLen(ForcedHeader."Upload Forced By"));
            ForcedHeader."Upload Forced At" := CurrentDateTime();
            ForcedHeader.Status := ForcedHeader.Status::Pending;
            ForcedHeader.Attempts := 0;
            ForcedHeader.Modify();
            ProcessDocument(EntryNo);
            ProcessHeaderPayments(EntryNo, true);
            ForcedHeader.Get(EntryNo);
            if ForcedHeader.Status = ForcedHeader.Status::Created then
                UploadedCount += 1;
        end;
    end;

    procedure CountForceUploadable(var RevoHeader: Record "Revo Invoice Header"): Integer
    var
        FilteredHeader: Record "Revo Invoice Header";
        EntryNos: List of [Integer];
    begin
        FilteredHeader.CopyFilters(RevoHeader);
        GetForceUploadable(FilteredHeader, EntryNos);
        exit(EntryNos.Count());
    end;

    local procedure GetForceUploadable(var RevoHeader: Record "Revo Invoice Header"; var EntryNos: List of [Integer])
    begin
        RevoHeader.SetFilter(Status, '%1|%2', RevoHeader.Status::Excluded, RevoHeader.Status::Error);
        if RevoHeader.FindSet() then
            repeat
                if RevoHeader.CanForceUpload() then
                    EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
    end;

    /// <summary>
    /// Borra los borradores filtrados sin que BC cree el documento vacío de numeración (Revo Draft Subscribers quita
    /// antes el nº de registro). La factura vuelve a Pendiente y se crea de nuevo con el mismo número al reprocesarla
    /// o en la próxima sincronización. Devuelve el nº de borradores borrados.
    /// </summary>
    procedure DeleteDrafts(var RevoHeader: Record "Revo Invoice Header") DeletedCount: Integer
    var
        DraftHeader: Record "Revo Invoice Header";
        SalesHeader: Record "Sales Header";
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
        foreach EntryNo in EntryNos do begin
            DraftHeader.Get(EntryNo);
            if SalesHeader.Get(DraftHeader."Sales Document Type", DraftHeader."Sales Document No.") then begin
                SalesHeader.SetHideValidationDialog(true);
                SalesHeader.Delete(true);
                DeletedCount += 1;
            end;
            DraftHeader.Get(EntryNo);
            if DraftHeader.UpdatePostedStatus() or DraftHeader.ResetIfDraftDeleted() then begin
                DraftHeader.UpdateChecks();
                DraftHeader.Modify();
            end;
            Commit();
        end;
    end;

    local procedure PostDocument(EntryNo: Integer; Force: Boolean): Boolean
    var
        RevoHeader: Record "Revo Invoice Header";
        BlockReason: Text;
        IgnoredMismatch: Text;
        ErrorText: Text;
    begin
        Commit();
        RevoHeader.Get(EntryNo);
        if RevoHeader.Status <> RevoHeader.Status::Created then
            exit(false);
        // Ya registrado por otro lado, documento vacío de numeración o borrador borrado: no hay nada que registrar.
        if RevoHeader.UpdatePostedStatus() or RevoHeader.ResetIfDraftDeleted() then begin
            RevoHeader.UpdateChecks();
            RevoHeader.Modify();
            Commit();
            exit(false);
        end;
        RevoHeader.UpdateChecks();
        BlockReason := RevoHeader.GetAutoPostBlockReason(Force);
        if Force then
            IgnoredMismatch := RevoHeader.GetAutoPostBlockReason(false);
        RevoHeader."Post Blocked Reason" := CopyStr(BlockReason, 1, MaxStrLen(RevoHeader."Post Blocked Reason"));
        RevoHeader.Modify();
        Commit();
        if BlockReason <> '' then
            exit(false);

        // Revo Doc. Poster ajusta la forma de pago y registra; vía Revo Posting Subscribers la factura Revo pasa a Registrado.
        ClearLastError();
        if Codeunit.Run(Codeunit::"Revo Doc. Poster", RevoHeader) then begin
            Commit();
            RevoHeader.Get(EntryNo);
            RevoHeader.UpdateChecks();
            if IgnoredMismatch <> '' then begin
                RevoHeader."Forced Post" := true;
                RevoHeader."Forced By" := CopyStr(UserId(), 1, MaxStrLen(RevoHeader."Forced By"));
                RevoHeader."Forced At" := CurrentDateTime();
                RevoHeader."Forced Reason" := CopyStr(IgnoredMismatch, 1, MaxStrLen(RevoHeader."Forced Reason"));
            end;
            RevoHeader.Modify();
            Commit();
            exit(true);
        end;

        ErrorText := GetLastErrorText();
        // Algunos errores de registro (p. ej. errores recopilados) llegan sin texto: se indica al menos dónde falló.
        if ErrorText = '' then
            ErrorText := StrSubstNo(NoErrorTextTxt, GetFirstCallStackLine(GetLastErrorCallStack()));
        RevoHeader.Get(EntryNo);
        RevoHeader."Post Blocked Reason" := CopyStr(StrSubstNo(PostErrorTxt, ErrorText), 1, MaxStrLen(RevoHeader."Post Blocked Reason"));
        RevoHeader.Modify();
        ErrorLogger.LogError(Enum::"Revo Log Area"::Posting, RevoHeader."Center Code", RevoHeader."Revo Invoice No.",
            RevoHeader."Entry No.", RevoHeader."Invoice Date", ErrorText);
        Commit();
        exit(false);
    end;

    local procedure GetFirstCallStackLine(CallStack: Text): Text
    var
        Lines: List of [Text];
        Line: Text;
    begin
        Lines := CallStack.Split('\');
        foreach Line in Lines do
            if Line.Trim() <> '' then
                exit(Line.Trim());
        exit('');
    end;

    procedure ReprocessHeaders(var RevoHeader: Record "Revo Invoice Header")
    var
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoHeader.SetFilter(Status, '%1|%2|%3|%4', RevoHeader.Status::Pending, RevoHeader.Status::Error, RevoHeader.Status::Created, RevoHeader.Status::Posted);
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
        foreach EntryNo in EntryNos do begin
            ProcessDocument(EntryNo);
            ProcessHeaderPayments(EntryNo, true);
        end;
    end;

    local procedure ImportDay(RevoCenter: Record "Revo Center"; ForDate: Date) ErrorText: Text
    var
        RevoImport: Codeunit "Revo Import";
    begin
        Commit();
        ClearLastError();
        RevoImport.SetImportDate(ForDate);
        if not RevoImport.Run(RevoCenter) then begin
            ErrorText := GetLastErrorText();
            ErrorLogger.LogError(Enum::"Revo Log Area"::Import, RevoCenter.Code, '', 0, ForDate, ErrorText);
        end;
        Commit();
    end;

    local procedure ProcessDocuments(CenterCode: Code[20]; OnlyDate: Date)
    var
        RevoHeader: Record "Revo Invoice Header";
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoSetup.GetSetup();
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetFilter(Status, '%1|%2', RevoHeader.Status::Pending, RevoHeader.Status::Error);
        RevoHeader.SetFilter(Attempts, '<%1', RevoSetup."Max Processing Attempts");
        if OnlyDate <> 0D then
            RevoHeader.SetRange("Invoice Date", OnlyDate);
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;

        foreach EntryNo in EntryNos do
            ProcessDocument(EntryNo);
    end;

    local procedure ProcessDocument(EntryNo: Integer)
    var
        RevoHeader: Record "Revo Invoice Header";
        ErrorText: Text;
    begin
        Commit();
        RevoHeader.Get(EntryNo);
        if RevoHeader.Status in [RevoHeader.Status::Created, RevoHeader.Status::Posted, RevoHeader.Status::Excluded] then
            exit;
        ClearLastError();
        if Codeunit.Run(Codeunit::"Revo Document Builder", RevoHeader) then begin
            Commit();
            exit;
        end;
        ErrorText := GetLastErrorText();
        RevoHeader.Get(EntryNo);
        RevoHeader.Status := RevoHeader.Status::Error;
        RevoHeader.Attempts += 1;
        RevoHeader."Error Message" := CopyStr(ErrorText, 1, MaxStrLen(RevoHeader."Error Message"));
        RevoHeader."Processed At" := CurrentDateTime();
        RevoHeader.UpdateChecks();
        RevoHeader.Modify();
        ErrorLogger.LogError(Enum::"Revo Log Area"::Document, RevoHeader."Center Code", RevoHeader."Revo Invoice No.",
            RevoHeader."Entry No.", RevoHeader."Invoice Date", ErrorText);
        Commit();
    end;

    local procedure ProcessPayments(CenterCode: Code[20]; OnlyDate: Date)
    var
        RevoHeader: Record "Revo Invoice Header";
        EntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetFilter(Status, '%1|%2', RevoHeader.Status::Created, RevoHeader.Status::Posted);
        if OnlyDate <> 0D then
            RevoHeader.SetRange("Invoice Date", OnlyDate);
        RevoHeader.SetFilter("Pending Payments", '>0');
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;

        foreach EntryNo in EntryNos do
            ProcessHeaderPayments(EntryNo, false);
    end;

    local procedure ProcessHeaderPayments(HeaderEntryNo: Integer; IgnoreAttempts: Boolean)
    var
        RevoPayment: Record "Revo Payment";
        PaymentEntryNos: List of [Integer];
        PaymentEntryNo: Integer;
    begin
        RevoSetup.GetSetup();
        RevoPayment.SetRange("Header Entry No.", HeaderEntryNo);
        RevoPayment.SetFilter(Status, '%1|%2', RevoPayment.Status::Pending, RevoPayment.Status::Error);
        if not IgnoreAttempts then
            RevoPayment.SetFilter(Attempts, '<%1', RevoSetup."Max Processing Attempts");
        if RevoPayment.FindSet() then
            repeat
                PaymentEntryNos.Add(RevoPayment."Entry No.");
            until RevoPayment.Next() = 0;

        foreach PaymentEntryNo in PaymentEntryNos do
            ProcessPayment(PaymentEntryNo);
        if PaymentEntryNos.Count() > 0 then
            RefreshPaymentIssue(HeaderEntryNo);
    end;

    /// <summary>
    /// Reprocesa los pagos seleccionados (pendientes o en error) sin límite de intentos.
    /// Solo pasan al diario los de facturas con documento ya creado en BC.
    /// </summary>
    /// <summary>
    /// Rehacer cobros: borra las líneas de diario SIN REGISTRAR de los cobros de las facturas seleccionadas y los vuelve a
    /// crear con la configuración actual (p. ej. tras asignar clientes pasarela u omitir un método). Una factura se salta
    /// entera, sin cambios, si alguno de sus cobros ya está registrado o su línea se borró a mano, o si hay en el diario
    /// líneas suyas que no creó la integración: así nunca se duplica un cobro.
    /// </summary>
    procedure RedoPayments(var RevoHeader: Record "Revo Invoice Header"; var Redone: Integer; var Skipped: Integer; var FirstReason: Text)
    var
        EntryNos: List of [Integer];
        EntryNo: Integer;
        Reason: Text;
    begin
        RevoHeader.SetFilter(Status, '%1|%2', RevoHeader.Status::Created, RevoHeader.Status::Posted);
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
        foreach EntryNo in EntryNos do
            if RedoHeaderPayments(EntryNo, Reason) then
                Redone += 1
            else begin
                Skipped += 1;
                if FirstReason = '' then
                    FirstReason := Reason;
            end;
    end;

    local procedure RedoHeaderPayments(HeaderEntryNo: Integer; var Reason: Text): Boolean
    var
        RevoHeader: Record "Revo Invoice Header";
        RevoPayment: Record "Revo Payment";
        GenJournalLine: Record "Gen. Journal Line";
        LineId: RecordId;
        LinesToDelete: List of [RecordId];
        PaymentEntryNos: List of [Integer];
        PaymentEntryNo: Integer;
        PaymentPoster: Codeunit "Revo Payment Poster";
        Unpaid: Boolean;
    begin
        RevoHeader.Get(HeaderEntryNo);
        // Si la factura sigue pendiente por el total, ningún cobro se registró: aunque falte su línea se puede rehacer.
        Unpaid := PaymentPoster.IsDocumentUnpaid(HeaderEntryNo);
        // 1. Las líneas que creó la integración deben seguir en el diario sin registrar (o la factura, sin cobrar).
        RevoPayment.SetRange("Header Entry No.", HeaderEntryNo);
        if RevoPayment.FindSet() then
            repeat
                PaymentEntryNos.Add(RevoPayment."Entry No.");
                // Un cobro ya registrado no se rehace: se duplicaría.
                if RevoPayment.Status = RevoPayment.Status::Posted then begin
                    Reason := StrSubstNo(RedoPaymentMissingTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method");
                    exit(false);
                end;
                if RevoPayment.Status = RevoPayment.Status::Created then begin
                    if (not AddLinkedLine(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name",
                        RevoPayment."Journal Line No.", RevoHeader."Revo Invoice No.", LinesToDelete)) and (not Unpaid)
                    then begin
                        Reason := StrSubstNo(RedoPaymentMissingTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method");
                        exit(false);
                    end;
                    if RevoPayment."Gateway Journal Line No." <> 0 then
                        if (not AddLinkedLine(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name",
                            RevoPayment."Gateway Journal Line No.", RevoHeader."Revo Invoice No.", LinesToDelete)) and (not Unpaid)
                        then begin
                            Reason := StrSubstNo(RedoPaymentMissingTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method");
                            exit(false);
                        end;
                    if RevoPayment."Tip Journal Line No." <> 0 then
                        if (not AddLinkedLine(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name",
                            RevoPayment."Tip Journal Line No.", RevoHeader."Revo Invoice No.", LinesToDelete)) and (not Unpaid)
                        then begin
                            Reason := StrSubstNo(RedoPaymentMissingTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method");
                            exit(false);
                        end;
                end;
            until RevoPayment.Next() = 0;
        // 2. Otras líneas de la factura en el diario: si las creó la integración (H3) se borran también; si no, no se toca.
        GenJournalLine.SetRange("External Document No.", RevoHeader."Revo Invoice No.");
        if GenJournalLine.FindSet() then
            repeat
                if not LinesToDelete.Contains(GenJournalLine.RecordId) then begin
                    if CopyStr(GenJournalLine.Comment, 1, StrLen(IntegrationCommentTok)) <> IntegrationCommentTok then begin
                        Reason := StrSubstNo(RedoForeignLineTxt, RevoHeader."Revo Invoice No.",
                            GenJournalLine."Journal Template Name", GenJournalLine."Journal Batch Name");
                        exit(false);
                    end;
                    LinesToDelete.Add(GenJournalLine.RecordId);
                end;
            until GenJournalLine.Next() = 0;
        // 3. Borrar, dejar los cobros en Pendiente y volver a crearlos con la configuración actual.
        foreach LineId in LinesToDelete do
            if GenJournalLine.Get(LineId) then
                GenJournalLine.Delete(true);
        foreach PaymentEntryNo in PaymentEntryNos do begin
            RevoPayment.Get(PaymentEntryNo);
            RevoPayment.Status := RevoPayment.Status::Pending;
            RevoPayment."Journal Template Name" := '';
            RevoPayment."Journal Batch Name" := '';
            RevoPayment."Journal Line No." := 0;
            RevoPayment."Gateway Journal Line No." := 0;
            RevoPayment."Tip Journal Line No." := 0;
            RevoPayment."Error Message" := '';
            RevoPayment.Attempts := 0;
            RevoPayment.Modify();
        end;
        Commit();
        foreach PaymentEntryNo in PaymentEntryNos do
            ProcessPayment(PaymentEntryNo);
        RefreshPaymentIssue(HeaderEntryNo);
        exit(true);
    end;

    local procedure AddLinkedLine(TemplateName: Code[10]; BatchName: Code[10]; LineNo: Integer; RevoInvoiceNo: Code[50]; var LinesToDelete: List of [RecordId]): Boolean
    var
        GenJournalLine: Record "Gen. Journal Line";
        PaymentPoster: Codeunit "Revo Payment Poster";
    begin
        if not PaymentPoster.FindOwnLine(TemplateName, BatchName, LineNo, RevoInvoiceNo, GenJournalLine) then
            exit(false);
        LinesToDelete.Add(GenJournalLine.RecordId);
        exit(true);
    end;

    procedure ReprocessPayments(var RevoPayment: Record "Revo Payment")
    var
        PaymentEntryNos: List of [Integer];
        HeaderEntryNos: List of [Integer];
        EntryNo: Integer;
    begin
        RevoPayment.SetFilter(Status, '%1|%2', RevoPayment.Status::Pending, RevoPayment.Status::Error);
        if RevoPayment.FindSet() then
            repeat
                PaymentEntryNos.Add(RevoPayment."Entry No.");
                if not HeaderEntryNos.Contains(RevoPayment."Header Entry No.") then
                    HeaderEntryNos.Add(RevoPayment."Header Entry No.");
            until RevoPayment.Next() = 0;
        foreach EntryNo in PaymentEntryNos do
            ProcessPayment(EntryNo);
        foreach EntryNo in HeaderEntryNos do
            RefreshPaymentIssue(EntryNo);
    end;

    local procedure RefreshPaymentIssue(HeaderEntryNo: Integer)
    var
        RevoHeader: Record "Revo Invoice Header";
    begin
        if not RevoHeader.Get(HeaderEntryNo) then
            exit;
        if RevoHeader.UpdateChecks() then begin
            RevoHeader.Modify();
            Commit();
        end;
    end;

    local procedure ProcessPayment(EntryNo: Integer)
    var
        RevoPayment: Record "Revo Payment";
        RevoHeader: Record "Revo Invoice Header";
        ErrorText: Text;
    begin
        Commit();
        RevoPayment.Get(EntryNo);
        if RevoPayment.Status in [RevoPayment.Status::Created, RevoPayment.Status::Skipped, RevoPayment.Status::Posted] then
            exit;
        RevoHeader.Get(RevoPayment."Header Entry No.");
        if not (RevoHeader.Status in [RevoHeader.Status::Created, RevoHeader.Status::Posted]) then
            exit;
        ClearLastError();
        if Codeunit.Run(Codeunit::"Revo Payment Builder", RevoPayment) then begin
            Commit();
            exit;
        end;
        ErrorText := GetLastErrorText();
        RevoPayment.Get(EntryNo);
        RevoPayment.Status := RevoPayment.Status::Error;
        RevoPayment.Attempts += 1;
        RevoPayment."Error Message" := CopyStr(ErrorText, 1, MaxStrLen(RevoPayment."Error Message"));
        RevoPayment."Processed At" := CurrentDateTime();
        RevoPayment.Modify();
        ErrorLogger.LogError(Enum::"Revo Log Area"::Payment, RevoPayment."Center Code", RevoHeader."Revo Invoice No.",
            RevoHeader."Entry No.", RevoHeader."Invoice Date", ErrorText);
        Commit();
    end;

    local procedure ResetAttempts(CenterCode: Code[20]; FromDate: Date; ToDate: Date)
    var
        RevoHeader: Record "Revo Invoice Header";
        RevoPayment: Record "Revo Payment";
    begin
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetRange("Invoice Date", FromDate, ToDate);
        if RevoHeader.FindSet() then
            repeat
                RevoPayment.SetRange("Header Entry No.", RevoHeader."Entry No.");
                RevoPayment.SetRange(Status, RevoPayment.Status::Error);
                RevoPayment.ModifyAll(Attempts, 0);
            until RevoHeader.Next() = 0;
        RevoHeader.SetRange(Status, RevoHeader.Status::Error);
        RevoHeader.ModifyAll(Attempts, 0);
        Commit();
    end;

    local procedure UpdateLastSync(CenterCode: Code[20]; SyncedDate: Date)
    var
        RevoCenter: Record "Revo Center";
    begin
        if not RevoCenter.Get(CenterCode) then
            exit;
        RevoCenter."Last Sync Date" := SyncedDate;
        RevoCenter."Last Sync At" := CurrentDateTime();
        RevoCenter.Modify();
        Commit();
    end;

    procedure CreateDailyJobQueueEntry()
    var
        JobQueueEntry: Record "Job Queue Entry";
    begin
        JobQueueEntry.SetRange("Object Type to Run", JobQueueEntry."Object Type to Run"::Codeunit);
        JobQueueEntry.SetRange("Object ID to Run", Codeunit::"Revo Sync Job");
        JobQueueEntry.SetRange("Recurring Job", true);
        if not JobQueueEntry.IsEmpty() then begin
            Message(DailyJobExistsMsg);
            exit;
        end;

        JobQueueEntry.Init();
        JobQueueEntry."Object Type to Run" := JobQueueEntry."Object Type to Run"::Codeunit;
        JobQueueEntry."Object ID to Run" := Codeunit::"Revo Sync Job";
        JobQueueEntry.Description := DailyJobDescriptionTxt;
        JobQueueEntry."Recurring Job" := true;
        JobQueueEntry."Run on Mondays" := true;
        JobQueueEntry."Run on Tuesdays" := true;
        JobQueueEntry."Run on Wednesdays" := true;
        JobQueueEntry."Run on Thursdays" := true;
        JobQueueEntry."Run on Fridays" := true;
        JobQueueEntry."Run on Saturdays" := true;
        JobQueueEntry."Run on Sundays" := true;
        JobQueueEntry."Starting Time" := 003000T;
        JobQueueEntry."Earliest Start Date/Time" := CreateDateTime(Today() + 1, 003000T);
        JobQueueEntry."Maximum No. of Attempts to Run" := 3;
        JobQueueEntry."Rerun Delay (sec.)" := 600;
        Codeunit.Run(Codeunit::"Job Queue - Enqueue", JobQueueEntry);
        Message(DailyJobCreatedMsg);
    end;

    procedure OpenRelaunchDialog(DefaultCenterCode: Code[20]; DefaultDate: Date)
    var
        RelaunchDialog: Page "Revo Relaunch Day";
        CenterCode: Code[20];
        ForDate: Date;
        ToDate: Date;
    begin
        RelaunchDialog.SetValues(DefaultCenterCode, DefaultDate);
        if RelaunchDialog.RunModal() <> Action::OK then
            exit;
        RelaunchDialog.GetValues(CenterCode, ForDate, ToDate);
        if ForDate = 0D then
            Error(DateRequiredErr);
        if ToDate = 0D then
            ToDate := ForDate;
        ValidateRange(ForDate, ToDate);
        EnqueueRelaunch(CenterCode, ForDate, ToDate);
        if ToDate = ForDate then
            Message(RelaunchQueuedMsg, CenterCode, ForDate)
        else
            Message(RelaunchRangeQueuedMsg, CenterCode, ForDate, ToDate, ToDate - ForDate + 1);
    end;

    /// <summary>
    /// Borra de la tabla intermedia las facturas Revo filtradas (la vista de la página) con sus líneas, enlaces, pagos y
    /// errores, y el registro de sincronizaciones de los días que queden sin facturas, para volver a importarlas con
    /// Relanzar día. No toca la configuración ni nada de BC (borradores, facturas registradas, diarios).
    /// </summary>
    procedure DeleteStagingHeaders(var RevoHeader: Record "Revo Invoice Header")
    var
        DelHeader: Record "Revo Invoice Header";
        RevoLine: Record "Revo Invoice Line";
        RevoPayment: Record "Revo Payment";
        ContentLink: Record "Revo Invoice Content Link";
        RevoErrorLog: Record "Revo Error Log";
        SyncLog: Record "Revo Sync Log";
        RemainingHeader: Record "Revo Invoice Header";
        Centers: List of [Code[20]];
        Dates: List of [Date];
        i: Integer;
        Selected: Integer;
    begin
        DelHeader.CopyFilters(RevoHeader);
        Selected := DelHeader.Count();
        if Selected = 0 then
            Error(NothingToDeleteErr);
        if not Confirm(DeleteStagingQst, false, Selected) then
            exit;
        if not Confirm(DeleteStagingConfirmQst, false) then
            exit;
        if DelHeader.FindSet() then
            repeat
                if not ContainsCenterDate(Centers, Dates, DelHeader."Center Code", DelHeader."Invoice Date") then begin
                    Centers.Add(DelHeader."Center Code");
                    Dates.Add(DelHeader."Invoice Date");
                end;
                RevoLine.SetRange("Header Entry No.", DelHeader."Entry No.");
                RevoLine.DeleteAll();
                RevoPayment.SetRange("Header Entry No.", DelHeader."Entry No.");
                RevoPayment.DeleteAll();
                ContentLink.SetCurrentKey("Header Entry No.");
                ContentLink.SetRange("Header Entry No.", DelHeader."Entry No.");
                ContentLink.DeleteAll();
                RevoErrorLog.SetRange("Header Entry No.", DelHeader."Entry No.");
                RevoErrorLog.DeleteAll();
            until DelHeader.Next() = 0;
        DelHeader.DeleteAll();

        // Registro de sincronizaciones: solo de los días que se quedan sin facturas.
        for i := 1 to Centers.Count() do begin
            RemainingHeader.Reset();
            RemainingHeader.SetRange("Center Code", Centers.Get(i));
            RemainingHeader.SetRange("Invoice Date", Dates.Get(i));
            if RemainingHeader.IsEmpty() then begin
                SyncLog.SetRange("Center Code", Centers.Get(i));
                SyncLog.SetRange("Invoice Date", Dates.Get(i));
                SyncLog.DeleteAll();
            end;
        end;
        Commit();
        Message(StagingDeletedMsg, Selected);
    end;

    local procedure ContainsCenterDate(Centers: List of [Code[20]]; Dates: List of [Date]; CenterCode: Code[20]; ForDate: Date): Boolean
    var
        i: Integer;
    begin
        for i := 1 to Centers.Count() do
            if (Centers.Get(i) = CenterCode) and (Dates.Get(i) = ForDate) then
                exit(true);
        exit(false);
    end;

    /// <summary>
    /// Relanza un rango de días de forma secuencial (un día detrás de otro) con una pausa entre días
    /// para no saturar la API de Revo. Cada día confirma sus cambios antes de pasar al siguiente.
    /// </summary>
    procedure RelaunchDays(CenterCode: Code[20]; FromDate: Date; ToDate: Date)
    var
        ForDate: Date;
    begin
        if ToDate = 0D then
            ToDate := FromDate;
        ValidateRange(FromDate, ToDate);
        for ForDate := FromDate to ToDate do begin
            RelaunchDay(CenterCode, ForDate);
            Commit();
            if ForDate < ToDate then
                Sleep(PauseBetweenDaysMs);
        end;
    end;

    /// <summary>
    /// Volcado (decisión de contabilidad: cierre de noviembre 2026): abre el diálogo de centro y fechas y encola el
    /// volcado en la cola de proyectos.
    /// </summary>
    procedure OpenBulkPostDialog(DefaultCenterCode: Code[20]; DefaultDate: Date)
    var
        RelaunchDialog: Page "Revo Relaunch Day";
        CenterCode: Code[20];
        ForDate: Date;
        ToDate: Date;
        CenterText: Text;
    begin
        RelaunchDialog.SetBulkPostMode();
        RelaunchDialog.SetValues(DefaultCenterCode, DefaultDate);
        if RelaunchDialog.RunModal() <> Action::OK then
            exit;
        RelaunchDialog.GetValues(CenterCode, ForDate, ToDate);
        if ForDate = 0D then
            Error(DateRequiredErr);
        if ToDate = 0D then
            ToDate := ForDate;
        ValidateRange(ForDate, ToDate);
        CenterText := CenterCode;
        if CenterText = '' then
            CenterText := AllCentersTxt;
        if not Confirm(BulkPostQst, false, CenterText, ForDate, ToDate, ToDate - ForDate + 1) then
            exit;
        EnqueueBulkPost(CenterCode, ForDate, ToDate);
        Message(BulkPostQueuedMsg);
    end;

    procedure EnqueueBulkPost(CenterCode: Code[20]; FromDate: Date; ToDate: Date)
    var
        JobQueueEntry: Record "Job Queue Entry";
    begin
        JobQueueEntry.Init();
        JobQueueEntry."Object Type to Run" := JobQueueEntry."Object Type to Run"::Codeunit;
        JobQueueEntry."Object ID to Run" := Codeunit::"Revo Sync Job";
        JobQueueEntry."Parameter String" := CopyStr(StrSubstNo('%1=%2;%3=%4;%5=%6;%7=%8', ModeParamTok, BulkPostModeTok,
            CenterParamTok, CenterCode, DateParamTok, Format(FromDate, 0, 9), ToDateParamTok, Format(ToDate, 0, 9)),
            1, MaxStrLen(JobQueueEntry."Parameter String"));
        JobQueueEntry.Description := CopyStr(StrSubstNo(BulkPostJobDescriptionTxt, CenterCode, FromDate, ToDate), 1, MaxStrLen(JobQueueEntry.Description));
        JobQueueEntry."Earliest Start Date/Time" := CurrentDateTime();
        JobQueueEntry."Maximum No. of Attempts to Run" := 1;
        Codeunit.Run(Codeunit::"Job Queue - Enqueue", JobQueueEntry);
    end;

    procedure IsBulkPostParameter(ParameterString: Text): Boolean
    var
        Parts: List of [Text];
        Part: Text;
    begin
        Parts := ParameterString.Split(';');
        foreach Part in Parts do
            if UpperCase(DelChr(Part, '=', ' ')) = StrSubstNo('%1=%2', ModeParamTok, BulkPostModeTok) then
                exit(true);
        exit(false);
    end;

    /// <summary>
    /// Volcado de un rango, día a día y centro a centro: registra las facturas que cuadran, rehace los cobros sin
    /// registrar que lo necesiten y los registra. Cada factura y cada sección van en su propia transacción: un error
    /// solo afecta a ese elemento (queda en el log) y el volcado sigue. No llama a la API de Revo.
    /// </summary>
    procedure BulkPostDays(CenterCode: Code[20]; FromDate: Date; ToDate: Date)
    var
        RevoCenter: Record "Revo Center";
        ReportedBatches: List of [Text];
        ForDate: Date;
    begin
        if ToDate = 0D then
            ToDate := FromDate;
        ValidateRange(FromDate, ToDate);
        for ForDate := FromDate to ToDate do begin
            RevoCenter.Reset();
            RevoCenter.SetRange(Enabled, true);
            if CenterCode <> '' then
                RevoCenter.SetRange(Code, CenterCode);
            if RevoCenter.FindSet() then
                repeat
                    BulkPostCenterDay(RevoCenter.Code, ForDate, ReportedBatches);
                until RevoCenter.Next() = 0;
        end;
    end;

    local procedure BulkPostCenterDay(CenterCode: Code[20]; ForDate: Date; var ReportedBatches: List of [Text])
    var
        RevoHeader: Record "Revo Invoice Header";
        LogEntryNo: Integer;
        UnpostedCount: Integer;
        FirstReason: Text;
    begin
        LogEntryNo := SyncLogger.StartRun(CenterCode, ForDate, Enum::"Revo Sync Run Type"::BulkPost);
        // 1. Estados al día (lo registrado a mano pasa a Registrado) y facturas/abonos que cuadran.
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        RevoHeader.SetRange("Invoice Date", ForDate);
        RefreshStatuses(RevoHeader);
        Commit();
        RevoHeader.Reset();
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetRange("Invoice Date", ForDate);
        PostMatchingHeaders(RevoHeader);
        // 2. Cobros de las facturas registradas del día.
        BulkPostPayments(CenterCode, ForDate, ReportedBatches, UnpostedCount, FirstReason);
        SyncLogger.FinishRun(LogEntryNo);
        SyncLogger.AddUnpostedPayments(LogEntryNo, UnpostedCount, FirstReason);
    end;

    /// <summary>
    /// Registra los cobros de las facturas registradas del día. Devuelve cuántas facturas se quedaron con cobros sin
    /// registrar y el primer motivo; el motivo queda también en el «Mensaje de error» de esos cobros (siguen Creados).
    /// </summary>
    local procedure BulkPostPayments(CenterCode: Code[20]; ForDate: Date; var ReportedBatches: List of [Text]; var UnpostedCount: Integer; var FirstReason: Text)
    var
        RevoHeader: Record "Revo Invoice Header";
        RevoPayment: Record "Revo Payment";
        PaymentBuilder: Codeunit "Revo Payment Builder";
        PaymentPoster: Codeunit "Revo Payment Poster";
        EntryNos: List of [Integer];
        EntryNo: Integer;
        Reason: Text;
        NeedsRedo: Boolean;
    begin
        RevoHeader.SetCurrentKey("Center Code", Status, "Invoice Date");
        RevoHeader.SetRange("Center Code", CenterCode);
        RevoHeader.SetRange(Status, RevoHeader.Status::Posted);
        RevoHeader.SetRange("Invoice Date", ForDate);
        RevoHeader.SetLoadFields("Entry No.");
        if RevoHeader.FindSet() then
            repeat
                EntryNos.Add(RevoHeader."Entry No.");
            until RevoHeader.Next() = 0;
        foreach EntryNo in EntryNos do begin
            // Cobros que aún no estaban en el diario (pendientes o en error) se crean ahora.
            ProcessHeaderPayments(EntryNo, true);
            RevoPayment.Reset();
            RevoPayment.SetRange("Header Entry No.", EntryNo);
            RevoPayment.SetRange(Status, RevoPayment.Status::Created);
            if not RevoPayment.IsEmpty() then begin
                NeedsRedo := false;
                if RevoPayment.FindSet() then
                    repeat
                        if PaymentBuilder.NeedsRedo(RevoPayment) then
                            NeedsRedo := true;
                    until NeedsRedo or (RevoPayment.Next() = 0);
                if NeedsRedo then
                    RedoHeaderPayments(EntryNo, Reason);
                Reason := '';
                if HasBatchWithSeries(EntryNo, ReportedBatches) then
                    Reason := BatchWithSeriesShortTxt
                else
                    PaymentPoster.PostHeader(EntryNo, Reason);
                RevoPayment.Reset();
                RevoPayment.SetRange("Header Entry No.", EntryNo);
                RevoPayment.SetRange(Status, RevoPayment.Status::Created);
                if not RevoPayment.IsEmpty() then begin
                    UnpostedCount += 1;
                    if Reason = '' then
                        Reason := PaymentsNotPostedTxt;
                    if FirstReason = '' then
                        FirstReason := Reason;
                    RevoPayment.ModifyAll("Error Message", CopyStr(Reason, 1, MaxStrLen(RevoPayment."Error Message")));
                    Commit();
                end;
                RefreshPaymentIssue(EntryNo);
            end;
        end;
    end;

    /// <summary>
    /// Una sección con Nº serie numera los cobros con la serie (G02001…) y BC exige registrarlos en orden: el volcado no
    /// los registra y lo deja en el log de errores una sola vez por sección y ejecución.
    /// </summary>
    local procedure HasBatchWithSeries(HeaderEntryNo: Integer; var ReportedBatches: List of [Text]): Boolean
    var
        RevoHeader: Record "Revo Invoice Header";
        RevoPayment: Record "Revo Payment";
        GenJournalBatch: Record "Gen. Journal Batch";
        BatchKey: Text;
        Found: Boolean;
    begin
        RevoPayment.SetRange("Header Entry No.", HeaderEntryNo);
        RevoPayment.SetRange(Status, RevoPayment.Status::Created);
        if RevoPayment.FindSet() then
            repeat
                if GenJournalBatch.Get(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name") then
                    if GenJournalBatch."No. Series" <> '' then begin
                        Found := true;
                        BatchKey := StrSubstNo('%1|%2', GenJournalBatch."Journal Template Name", GenJournalBatch.Name);
                        if not ReportedBatches.Contains(BatchKey) then begin
                            ReportedBatches.Add(BatchKey);
                            RevoHeader.Get(HeaderEntryNo);
                            ErrorLogger.LogError(Enum::"Revo Log Area"::Posting, RevoHeader."Center Code", RevoHeader."Revo Invoice No.",
                                HeaderEntryNo, RevoHeader."Invoice Date",
                                StrSubstNo(BatchWithSeriesTxt, GenJournalBatch."Journal Template Name", GenJournalBatch.Name, GenJournalBatch."No. Series"));
                            Commit();
                        end;
                    end;
            until RevoPayment.Next() = 0;
        exit(Found);
    end;

    procedure EnqueueRelaunch(CenterCode: Code[20]; ForDate: Date)
    begin
        EnqueueRelaunch(CenterCode, ForDate, ForDate);
    end;

    procedure EnqueueRelaunch(CenterCode: Code[20]; FromDate: Date; ToDate: Date)
    var
        JobQueueEntry: Record "Job Queue Entry";
    begin
        JobQueueEntry.Init();
        JobQueueEntry."Object Type to Run" := JobQueueEntry."Object Type to Run"::Codeunit;
        JobQueueEntry."Object ID to Run" := Codeunit::"Revo Sync Job";
        JobQueueEntry."Parameter String" := CopyStr(BuildRelaunchParameter(CenterCode, FromDate, ToDate), 1, MaxStrLen(JobQueueEntry."Parameter String"));
        if ToDate = FromDate then
            JobQueueEntry.Description := CopyStr(StrSubstNo(RelaunchJobDescriptionTxt, CenterCode, FromDate), 1, MaxStrLen(JobQueueEntry.Description))
        else
            JobQueueEntry.Description := CopyStr(StrSubstNo(RelaunchRangeJobDescriptionTxt, CenterCode, FromDate, ToDate), 1, MaxStrLen(JobQueueEntry.Description));
        JobQueueEntry."Earliest Start Date/Time" := CurrentDateTime();
        JobQueueEntry."Maximum No. of Attempts to Run" := 1;
        Codeunit.Run(Codeunit::"Job Queue - Enqueue", JobQueueEntry);
    end;

    procedure BuildRelaunchParameter(CenterCode: Code[20]; ForDate: Date): Text
    begin
        exit(BuildRelaunchParameter(CenterCode, ForDate, ForDate));
    end;

    procedure BuildRelaunchParameter(CenterCode: Code[20]; FromDate: Date; ToDate: Date): Text
    begin
        if ToDate <= FromDate then
            exit(StrSubstNo('%1=%2;%3=%4', CenterParamTok, CenterCode, DateParamTok, Format(FromDate, 0, 9)));
        exit(StrSubstNo('%1=%2;%3=%4;%5=%6', CenterParamTok, CenterCode, DateParamTok, Format(FromDate, 0, 9), ToDateParamTok, Format(ToDate, 0, 9)));
    end;

    local procedure ValidateRange(FromDate: Date; ToDate: Date)
    begin
        InitLimits();
        if ToDate < FromDate then
            Error(InvalidRangeErr, ToDate, FromDate);
        if ToDate - FromDate + 1 > MaxRelaunchDays then
            Error(RangeTooLongErr, MaxRelaunchDays, ToDate - FromDate + 1);
    end;

    local procedure InitLimits()
    begin
        MaxRelaunchDays := 31;
        PauseBetweenDaysMs := 5000;
    end;

    procedure ParseParameters(ParameterString: Text; var CenterCode: Code[20]; var ForDate: Date)
    var
        ToDate: Date;
    begin
        ParseParameters(ParameterString, CenterCode, ForDate, ToDate);
    end;

    procedure ParseParameters(ParameterString: Text; var CenterCode: Code[20]; var ForDate: Date; var ToDate: Date)
    var
        Parts: List of [Text];
        Part: Text;
        KeyName: Text;
        KeyValue: Text;
        EqualPos: Integer;
    begin
        CenterCode := '';
        ForDate := 0D;
        ToDate := 0D;
        Parts := ParameterString.Split(';');
        foreach Part in Parts do begin
            EqualPos := StrPos(Part, '=');
            if EqualPos > 0 then begin
                KeyName := UpperCase(DelChr(CopyStr(Part, 1, EqualPos - 1), '<>', ' '));
                KeyValue := DelChr(CopyStr(Part, EqualPos + 1), '<>', ' ');
                case KeyName of
                    CenterParamTok:
                        CenterCode := CopyStr(KeyValue, 1, MaxStrLen(CenterCode));
                    DateParamTok:
                        if not Evaluate(ForDate, KeyValue, 9) then
                            ForDate := 0D;
                    ToDateParamTok:
                        if not Evaluate(ToDate, KeyValue, 9) then
                            ToDate := 0D;
                end;
            end;
        end;
    end;
}
