/// <summary>
/// Pasa la factura Revo a Registrado en cuanto alguien registra en BC el borrador que creó la integración,
/// y copia la hora del ticket al campo "Hora Factura" del documento registrado (la extensión Ceroone no la copia).
/// Nunca debe interrumpir el registro: si no encuentra la factura Revo o el campo, no hace nada.
/// </summary>
codeunit 50410 "Revo Posting Subscribers"
{
    Access = Internal;
    Permissions = tabledata "Revo Invoice Header" = rm,
                  tabledata "Sales Invoice Header" = rm,
                  tabledata "Sales Cr.Memo Header" = rm;

    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Sales-Post", 'OnAfterPostSalesDoc', '', false, false)]
    local procedure OnAfterPostSalesDoc(var SalesHeader: Record "Sales Header"; SalesInvHdrNo: Code[20]; SalesCrMemoHdrNo: Code[20]; PreviewMode: Boolean)
    var
        RevoHeader: Record "Revo Invoice Header";
        PostedDocumentNo: Code[20];
    begin
        if PreviewMode then
            exit;
        case SalesHeader."Document Type" of
            SalesHeader."Document Type"::Invoice:
                PostedDocumentNo := SalesInvHdrNo;
            SalesHeader."Document Type"::"Credit Memo":
                PostedDocumentNo := SalesCrMemoHdrNo;
            else
                exit;
        end;
        if PostedDocumentNo = '' then
            exit;

        RevoHeader.SetCurrentKey("Sales Document Type", "Sales Document No.");
        RevoHeader.SetRange("Sales Document Type", SalesHeader."Document Type");
        RevoHeader.SetRange("Sales Document No.", SalesHeader."No.");
        RevoHeader.SetRange(Status, RevoHeader.Status::Created);
        if not RevoHeader.FindFirst() then
            exit;
        RevoHeader.MarkPosted(PostedDocumentNo);
        RevoHeader.Modify();
        CopyInvoiceTimeToPosted(RevoHeader);
    end;

    /// <summary>
    /// Abonos de Revo sin «Nº factura corregida» (Revo no envía la factura que rectifica): BC España pregunta «¿Desea
    /// continuar?» y, si se responde No, cancela el registro (CCAR-000000526, 19/11/2026). Para los documentos de la
    /// integración se responde Sí sin preguntar, salvo que la configuración de ventas haga obligatorio el dato o el tipo
    /// de corrección lo exija: entonces BC hace su comprobación normal.
    /// </summary>
    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Sales-Post", 'OnBeforeCheckCorrectedInvoice', '', false, false)]
    local procedure OnBeforeCheckCorrectedInvoice(var SalesHeader: Record "Sales Header"; var IsHandled: Boolean)
    var
        SalesSetup: Record "Sales & Receivables Setup";
    begin
        if not SalesHeader."Revo Integration Doc." then
            exit;
        if SalesHeader."Corrected Invoice No." <> '' then
            exit;
        if SalesHeader."Correction Type" in [SalesHeader."Correction Type"::Replacement, SalesHeader."Correction Type"::Removal] then
            exit;
        if not SalesSetup.Get() then
            exit;
        if SalesSetup."Correct. Doc. No. Mandatory" then
            exit;
        IsHandled := true;
    end;

    /// <summary>
    /// Reembolso de un abono con cliente pasarela: la línea de la pasarela es de tipo Abono y, sin serie en la sección,
    /// lleva como Nº documento el nº del abono de venta. BC lo rechaza («Ya existe la venta Abono GALR-000001243»,
    /// volcado del sandbox, 01/12/2026) porque el abono ya está registrado con ese nº. Solo se omite esa comprobación
    /// para la línea pasarela de un cobro Revo de ese mismo abono; el resto de líneas siguen la comprobación normal.
    /// </summary>
    [EventSubscriber(ObjectType::Codeunit, Codeunit::"Gen. Jnl.-Check Line", 'OnBeforeCheckSalesDocNoIsNotUsed', '', false, false)]
    local procedure OnBeforeCheckSalesDocNoIsNotUsed(DocType: Option; DocNo: Code[20]; var IsHandled: Boolean; GenJournalLine: Record "Gen. Journal Line"; var OldCustLedgerEntry: Record "Cust. Ledger Entry")
    var
        RevoHeader: Record "Revo Invoice Header";
        RevoPayment: Record "Revo Payment";
    begin
        if IsHandled then
            exit;
        if GenJournalLine."Document Type" <> GenJournalLine."Document Type"::"Credit Memo" then
            exit;
        if GenJournalLine."Account Type" <> GenJournalLine."Account Type"::Customer then
            exit;
        if DocNo = '' then
            exit;
        RevoHeader.SetCurrentKey("Sales Document Type", "Sales Document No.");
        RevoHeader.SetRange("Sales Document Type", RevoHeader."Sales Document Type"::"Credit Memo");
        RevoHeader.SetRange("Sales Document No.", DocNo);
        if not RevoHeader.FindSet() then
            exit;
        repeat
            RevoPayment.Reset();
            RevoPayment.SetCurrentKey("Header Entry No.");
            RevoPayment.SetRange("Header Entry No.", RevoHeader."Entry No.");
            RevoPayment.SetRange("Journal Template Name", GenJournalLine."Journal Template Name");
            RevoPayment.SetRange("Journal Batch Name", GenJournalLine."Journal Batch Name");
            RevoPayment.SetRange("Gateway Journal Line No.", GenJournalLine."Line No.");
            if not RevoPayment.IsEmpty() then begin
                IsHandled := true;
                exit;
            end;
        until RevoHeader.Next() = 0;
    end;

    /// <summary>
    /// Completa la hora en los documentos registrados de facturas Revo que se registraron sin ella.
    /// Devuelve el nº de documentos actualizados.
    /// </summary>
    procedure BackfillPostedInvoiceTimes() Updated: Integer
    var
        RevoHeader: Record "Revo Invoice Header";
    begin
        RevoHeader.SetRange(Status, RevoHeader.Status::Posted);
        RevoHeader.SetFilter("Posted Document No.", '<>%1', '');
        RevoHeader.SetFilter("Invoice Time", '<>%1', 0T);
        if RevoHeader.FindSet() then
            repeat
                if CopyInvoiceTimeToPosted(RevoHeader) then
                    Updated += 1;
            until RevoHeader.Next() = 0;
    end;

    local procedure CopyInvoiceTimeToPosted(RevoHeader: Record "Revo Invoice Header"): Boolean
    var
        SalesInvoiceHeader: Record "Sales Invoice Header";
        SalesCrMemoHeader: Record "Sales Cr.Memo Header";
        DocumentBuilder: Codeunit "Revo Document Builder";
        RecRef: RecordRef;
    begin
        if RevoHeader."Sales Document Type" = RevoHeader."Sales Document Type"::"Credit Memo" then begin
            if not SalesCrMemoHeader.Get(RevoHeader."Posted Document No.") then
                exit(false);
            RecRef.GetTable(SalesCrMemoHeader);
        end else begin
            if not SalesInvoiceHeader.Get(RevoHeader."Posted Document No.") then
                exit(false);
            RecRef.GetTable(SalesInvoiceHeader);
        end;
        if not DocumentBuilder.ApplyInvoiceTimeToRecRef(RecRef, RevoHeader."Invoice Time") then
            exit(false);
        RecRef.Modify();
        exit(true);
    end;
}
