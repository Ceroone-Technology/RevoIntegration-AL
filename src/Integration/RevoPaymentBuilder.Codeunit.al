/// <summary>
/// Crea la línea de diario general de cobro/reembolso SIN REGISTRAR para un pago Revo (y, si el método tiene cliente
/// pasarela, una segunda línea a ese cliente con el mismo nº de documento).
/// Reglas (Laravel SubmitPaymentsInvoicesJob):
///  - Importe 0 u método con acción "Omitir" (antes: Transferencia/Transferencia Bancaria/Crédito/Credito) -> omitido.
///  - Plantilla/sección por centro + método (antes: GUID de journal por centro en ClientNameEnum).
///  - Fecha registro = max(fecha pago, fecha factura).
///  - Factura: Pago, importe negativo, liquida Factura nº Revo. Abono: Reembolso, importe positivo, liquida Abono.
///  - Importe = cobro de Revo con el signo contrario; si sale al revés de lo normal (cambio devuelto con otro método),
///    la línea va sin tipo de documento ni liquidación (H5).
///  - Con cliente pasarela: segunda línea a la pasarela, tipo Efecto (o Abono si es devolución), con la factura Revo en la
///    descripción; la forma de pago es la del cliente pasarela (debe crear efectos).
/// </summary>
codeunit 50405 "Revo Payment Builder"
{
    TableNo = "Revo Payment";

    trigger OnRun()
    begin
        CreateJournalLine(Rec);
    end;

    var
        DimHelper: Codeunit "Revo Dimension Helper";
        DocumentNotCreatedErr: Label 'El documento de venta de la factura Revo %1 no está creado.', Comment = '%1 = nº factura';
        MethodNotMappedErr: Label 'Método de pago Revo "%1" sin mapeo en el centro %2.', Comment = '%1 = método, %2 = centro';
        ZeroAmountTxt: Label 'Importe 0.';
        SkippedMethodTxt: Label 'Método configurado como omitido.';
        PreExistingTxt: Label 'Documento preexistente en BC: pagos no generados para evitar duplicados.';
        PaymentDescriptionTxt: Label 'Factura %1 - %2 (%3)', Comment = '%1 = nº factura Revo, %2 = método de pago, %3 = caja';
        PaymentMethodTxt: Label 'Metodo de pago: %1', Comment = '%1 = método de pago';
        GatewayDescriptionTxt: Label 'Factura %1 - %2', Comment = '%1 = nº factura Revo, %2 = método de pago';
        CrMemoPaymentDescriptionTxt: Label 'Abono %1 - %2 (%3)', Comment = '%1 = nº abono Revo, %2 = método de pago, %3 = caja';
        CrMemoGatewayDescriptionTxt: Label 'Abono %1 - %2', Comment = '%1 = nº abono Revo, %2 = método de pago';
        TipDescriptionTxt: Label 'Propina factura %1 - %2', Comment = '%1 = nº factura Revo, %2 = método de pago';
        BillSuffixTok: Label '%1-%2', Locked = true;
        TipAccountMissingErr: Label 'El método "%1" del centro %2 contabiliza propinas, pero falta la Cuenta propinas en la Configuración Revo.', Comment = '%1 = método, %2 = centro';

    procedure CreateJournalLine(var RevoPayment: Record "Revo Payment")
    var
        RevoHeader: Record "Revo Invoice Header";
        RevoCenter: Record "Revo Center";
        PayMethodMapping: Record "Revo Pay. Method Mapping";
        GenJournalBatch: Record "Gen. Journal Batch";
        GenJournalLine: Record "Gen. Journal Line";
        LastGenJournalLine: Record "Gen. Journal Line";
        RevoSetup: Record "Revo Setup";
        LineAmount: Decimal;
        TipAmount: Decimal;
        GatewayLineNo: Integer;
        TipLineNo: Integer;
        IsCreditMemo: Boolean;
        IsReversed: Boolean;
    begin
        RevoHeader.Get(RevoPayment."Header Entry No.");
        if not (RevoHeader.Status in [RevoHeader.Status::Created, RevoHeader.Status::Posted]) then
            Error(DocumentNotCreatedErr, RevoHeader."Revo Invoice No.");
        if RevoHeader."Pre-existing Document" then begin
            MarkSkipped(RevoPayment, PreExistingTxt);
            exit;
        end;
        // Importe 0 sin mapeo: se omite como siempre (no hay nada que cobrar ni método que configurar).
        if not PayMethodMapping.Get(RevoPayment."Center Code", RevoPayment."Payment Method") then begin
            if RevoPayment.Amount = 0 then begin
                MarkSkipped(RevoPayment, ZeroAmountTxt);
                exit;
            end;
            Error(MethodNotMappedErr, RevoPayment."Payment Method", RevoPayment."Center Code");
        end;
        if PayMethodMapping."Mapping Action" = PayMethodMapping."Mapping Action"::Skip then begin
            MarkSkipped(RevoPayment, SkippedMethodTxt);
            exit;
        end;
        IsCreditMemo := RevoHeader."Sales Document Type" = RevoHeader."Sales Document Type"::"Credit Memo";
        // Importe 0: se omite, salvo que traiga propina a contabilizar (cobro solo de propina en el datáfono).
        if RevoPayment.Amount = 0 then begin
            TipAmount := GetTipToPost(RevoPayment, PayMethodMapping, IsCreditMemo, false);
            if TipAmount = 0 then begin
                MarkSkipped(RevoPayment, ZeroAmountTxt);
                exit;
            end;
        end;
        PayMethodMapping.TestField("Journal Template Name");
        PayMethodMapping.TestField("Journal Batch Name");
        GenJournalBatch.Get(PayMethodMapping."Journal Template Name", PayMethodMapping."Journal Batch Name");
        RevoCenter.Get(RevoPayment."Center Code");
        if RevoPayment.Amount = 0 then begin
            CreateTipOnlyLines(RevoPayment, RevoHeader, RevoCenter, PayMethodMapping, GenJournalBatch, TipAmount);
            exit;
        end;
        // Importe de la línea = cobro de Revo con el signo contrario: un cobro de factura (+) abona al cliente (−) y
        // uno de abono (−) le carga (+). Un cobro negativo en una factura (cambio devuelto con otro método) da una
        // línea positiva: ya no es un Pago que liquide la factura, sino un cargo suelto (H5).
        LineAmount := -RevoPayment.Amount;
        IsReversed := (IsCreditMemo and (LineAmount < 0)) or ((not IsCreditMemo) and (LineAmount > 0));
        // Propina: se comprueba la cuenta antes de crear ninguna línea, para no dejar el cobro a medias.
        TipAmount := GetTipToPost(RevoPayment, PayMethodMapping, IsCreditMemo, IsReversed);
        if TipAmount <> 0 then begin
            RevoSetup.GetSetup();
            if RevoSetup."Tip G/L Account No." = '' then
                Error(TipAccountMissingErr, RevoPayment."Payment Method", RevoPayment."Center Code");
        end;

        // Bloqueo antes de leer el último nº de línea: dos procesos a la vez en la misma sección (dos relanzamientos,
        // o un relanzamiento y la tarea diaria) calculaban el mismo nº y uno fallaba con «Ya existe el registro» (H4).
        LastGenJournalLine.LockTable();
        LastGenJournalLine.SetRange("Journal Template Name", GenJournalBatch."Journal Template Name");
        LastGenJournalLine.SetRange("Journal Batch Name", GenJournalBatch.Name);
        if LastGenJournalLine.FindLast() then;

        GenJournalLine.Init();
        GenJournalLine."Journal Template Name" := GenJournalBatch."Journal Template Name";
        GenJournalLine."Journal Batch Name" := GenJournalBatch.Name;
        GenJournalLine."Line No." := LastGenJournalLine."Line No." + 10000;
        GenJournalLine.SetUpNewLine(LastGenJournalLine, 0, true);

        GenJournalLine.Validate("Posting Date", GetPostingDate(RevoPayment, RevoHeader));
        if IsReversed then
            GenJournalLine.Validate("Document Type", GenJournalLine."Document Type"::" ")
        else
            if IsCreditMemo then
                GenJournalLine.Validate("Document Type", GenJournalLine."Document Type"::Refund)
            else
                GenJournalLine.Validate("Document Type", GenJournalLine."Document Type"::Payment);
        GenJournalLine.Validate("Account Type", GenJournalLine."Account Type"::Customer);
        GenJournalLine.Validate("Account No.", RevoHeader."Customer No.");
        // Con serie en la sección se respeta su numeración (la contabilización exige secuencia).
        if GenJournalBatch."No. Series" = '' then
            GenJournalLine."Document No." := RevoHeader."Sales Document No.";
        GenJournalLine."External Document No." := CopyStr(RevoHeader."Revo Invoice No.", 1, MaxStrLen(GenJournalLine."External Document No."));
        // Factura y forma de pago también en la línea del cliente, para identificar el cobro desde su ficha (Pablo, 17/11/2026).
        GenJournalLine.Description := CopyStr(GetPaymentDescription(RevoHeader, RevoPayment), 1, MaxStrLen(GenJournalLine.Description));
        GenJournalLine.Comment := CopyStr(StrSubstNo(PaymentMethodTxt, RevoPayment."Payment Method"), 1, MaxStrLen(GenJournalLine.Comment));
        GenJournalLine.Validate(Amount, LineAmount);

        // Asignación directa: el documento aún es borrador; la liquidación se resuelve al registrar.
        // Un cargo suelto (IsReversed) no puede liquidar el documento: se queda abierto en el cliente.
        if not IsReversed then begin
            if IsCreditMemo then
                GenJournalLine."Applies-to Doc. Type" := GenJournalLine."Applies-to Doc. Type"::"Credit Memo"
            else
                GenJournalLine."Applies-to Doc. Type" := GenJournalLine."Applies-to Doc. Type"::Invoice;
            GenJournalLine."Applies-to Doc. No." := RevoHeader."Sales Document No.";
        end;

        if PayMethodMapping."Payment Method Code" <> '' then
            GenJournalLine.Validate("Payment Method Code", PayMethodMapping."Payment Method Code");
        // Con cliente pasarela la contrapartida va en una segunda línea (BC no admite cliente contra cliente en una línea).
        if PayMethodMapping."Gateway Customer No." <> '' then begin
            GenJournalLine.Validate("Bal. Account Type", GenJournalLine."Bal. Account Type"::"G/L Account");
            GenJournalLine.Validate("Bal. Account No.", '');
        end;
        DimHelper.ApplyCenterDimension(RevoCenter, GenJournalLine."Dimension Set ID",
            GenJournalLine."Shortcut Dimension 1 Code", GenJournalLine."Shortcut Dimension 2 Code");
        OnBeforeInsertGenJournalLine(GenJournalLine, RevoPayment, RevoHeader);
        GenJournalLine.Insert(true);
        GatewayLineNo := 0;
        TipLineNo := 0;
        if PayMethodMapping."Gateway Customer No." <> '' then
            GatewayLineNo := InsertGatewayLine(GenJournalLine, PayMethodMapping."Gateway Customer No.", RevoCenter, RevoHeader, RevoPayment, TipAmount);
        if TipAmount <> 0 then
            TipLineNo := InsertTipLine(GenJournalLine, GatewayLineNo, RevoSetup."Tip G/L Account No.", RevoCenter, RevoHeader, RevoPayment, TipAmount);

        RevoPayment.Status := RevoPayment.Status::Created;
        RevoPayment."Journal Template Name" := GenJournalLine."Journal Template Name";
        RevoPayment."Journal Batch Name" := GenJournalLine."Journal Batch Name";
        RevoPayment."Journal Line No." := GenJournalLine."Line No.";
        RevoPayment."Gateway Journal Line No." := GatewayLineNo;
        RevoPayment."Tip Journal Line No." := TipLineNo;
        RevoPayment."Error Message" := '';
        RevoPayment."Processed At" := CurrentDateTime();
        RevoPayment.Modify(true);
    end;

    /// <summary>
    /// Cobro con pasarela: línea al cliente pasarela por el importe contrario y con el mismo nº de documento, de modo
    /// que el documento cuadra y el importe queda pendiente en la pasarela hasta su liquidación. Tipo de documento
    /// Efecto si carga a la pasarela (cobro), para que quede en Cartera y se liquide desde allí (reunión con Luis del
    /// 12/11/2026), y Abono si le abona (devolución). Nº efecto = nº de movimiento del cobro Revo: BC no admite dos
    /// efectos con el mismo Nº documento y Nº efecto, y la sección repite el Nº documento en todas sus líneas (H2), así
    /// que un 1, 2… por factura chocaba («Ya existe efecto G02001/1», 15/11/2026). Forma de pago = la del cliente pasarela.
    /// La factura de Revo va en Nº documento externo y en la descripción, para verla en los movimientos de la pasarela.
    /// </summary>
    local procedure InsertGatewayLine(PaymentLine: Record "Gen. Journal Line"; GatewayCustomerNo: Code[20]; RevoCenter: Record "Revo Center"; RevoHeader: Record "Revo Invoice Header"; RevoPayment: Record "Revo Payment"; TipAmount: Decimal): Integer
    var
        GatewayLine: Record "Gen. Journal Line";
    begin
        GatewayLine.Init();
        GatewayLine."Journal Template Name" := PaymentLine."Journal Template Name";
        GatewayLine."Journal Batch Name" := PaymentLine."Journal Batch Name";
        GatewayLine."Line No." := PaymentLine."Line No." + 10000;
        GatewayLine.SetUpNewLine(PaymentLine, PaymentLine.Amount, true);
        GatewayLine.Validate("Posting Date", PaymentLine."Posting Date");
        GatewayLine.Validate("Account Type", GatewayLine."Account Type"::Customer);
        GatewayLine.Validate("Account No.", GatewayCustomerNo);
        GatewayLine.Validate("Bal. Account Type", GatewayLine."Bal. Account Type"::"G/L Account");
        GatewayLine.Validate("Bal. Account No.", '');
        GatewayLine."External Document No." := PaymentLine."External Document No.";
        GatewayLine.Comment := PaymentLine.Comment;
        // Con propina, el efecto es lo cobrado en el datáfono (cobro + propina), que es lo que liquida la pasarela.
        GatewayLine.Validate(Amount, -PaymentLine.Amount + TipAmount);
        // La forma de pago es la del cliente pasarela (la trae Account No.); solo si no tiene, la del cobro.
        if (GatewayLine."Payment Method Code" = '') and (PaymentLine."Payment Method Code" <> '') then
            GatewayLine.Validate("Payment Method Code", PaymentLine."Payment Method Code");
        if GatewayLine.Amount > 0 then begin
            GatewayLine.Validate("Document Type", GatewayLine."Document Type"::Bill);
            GatewayLine.Validate("Bill No.", GetBillNo(RevoPayment, PaymentLine."Document No."));
        end else
            GatewayLine.Validate("Document Type", GatewayLine."Document Type"::"Credit Memo");
        GatewayLine."Document No." := PaymentLine."Document No.";
        GatewayLine.Validate("Due Date", PaymentLine."Posting Date");
        GatewayLine.Description := CopyStr(GetGatewayDescription(RevoHeader, RevoPayment), 1, MaxStrLen(GatewayLine.Description));
        DimHelper.ApplyCenterDimension(RevoCenter, GatewayLine."Dimension Set ID",
            GatewayLine."Shortcut Dimension 1 Code", GatewayLine."Shortcut Dimension 2 Code");
        GatewayLine.Insert(true);
        exit(GatewayLine."Line No.");
    end;

    /// <summary>
    /// Propina a contabilizar: solo si el método la contabiliza (Contabilizar propinas, que exige cliente pasarela), el
    /// cobro es de factura y normal (no devolución ni cambio devuelto, H5) y Revo trae propina. En Revo la propina no
    /// está incluida en Amount: lo cobrado en el datáfono es Amount + Tip (CCAS-000097440: 0,80 + 11,30 = 12,10).
    /// Decisión de contabilidad (Pablo, 23/11/2026): solo Visa, cuenta 465 por empresa; las de efectivo no se registran.
    /// </summary>
    local procedure GetTipToPost(RevoPayment: Record "Revo Payment"; PayMethodMapping: Record "Revo Pay. Method Mapping"; IsCreditMemo: Boolean; IsReversed: Boolean): Decimal
    begin
        if not PayMethodMapping."Post Tips" then
            exit(0);
        if PayMethodMapping."Gateway Customer No." = '' then
            exit(0);
        if IsCreditMemo or IsReversed then
            exit(0);
        if RevoPayment.Tip <= 0 then
            exit(0);
        exit(RevoPayment.Tip);
    end;

    /// <summary>
    /// Línea de la propina: al haber de la cuenta de propinas por el importe de la propina, con el mismo nº de documento,
    /// sin contrapartida. Cuadra el documento: pago al cliente (haber, venta) + propina (haber) = efecto (debe, total).
    /// Lleva el mismo Nº documento externo y comentario que el cobro, para que Rehacer cobros y Registrar cobros la
    /// reconozcan como de la integración.
    /// </summary>
    local procedure InsertTipLine(PaymentLine: Record "Gen. Journal Line"; GatewayLineNo: Integer; TipAccountNo: Code[20]; RevoCenter: Record "Revo Center"; RevoHeader: Record "Revo Invoice Header"; RevoPayment: Record "Revo Payment"; TipAmount: Decimal): Integer
    var
        TipLine: Record "Gen. Journal Line";
    begin
        TipLine.Init();
        TipLine."Journal Template Name" := PaymentLine."Journal Template Name";
        TipLine."Journal Batch Name" := PaymentLine."Journal Batch Name";
        TipLine."Line No." := GatewayLineNo + 10000;
        TipLine.SetUpNewLine(PaymentLine, PaymentLine.Amount, true);
        TipLine.Validate("Posting Date", PaymentLine."Posting Date");
        TipLine.Validate("Document Type", TipLine."Document Type"::" ");
        TipLine.Validate("Account Type", TipLine."Account Type"::"G/L Account");
        TipLine.Validate("Account No.", TipAccountNo);
        TipLine.Validate("Bal. Account Type", TipLine."Bal. Account Type"::"G/L Account");
        TipLine.Validate("Bal. Account No.", '');
        TipLine."Document No." := PaymentLine."Document No.";
        TipLine."External Document No." := PaymentLine."External Document No.";
        TipLine.Comment := PaymentLine.Comment;
        TipLine.Description := CopyStr(StrSubstNo(TipDescriptionTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method"),
            1, MaxStrLen(TipLine.Description));
        TipLine.Validate(Amount, -TipAmount);
        DimHelper.ApplyCenterDimension(RevoCenter, TipLine."Dimension Set ID",
            TipLine."Shortcut Dimension 1 Code", TipLine."Shortcut Dimension 2 Code");
        TipLine.Insert(true);
        exit(TipLine."Line No.");
    end;

    /// <summary>
    /// Nº efecto: nº de movimiento del cobro Revo, único en la empresa (ver InsertGatewayLine). Si ese efecto ya existe
    /// para el documento (un cobro registrado, anulado con contraasiento y vuelto a generar: su efecto sigue en
    /// Documentos cerrados), se añade un sufijo -2, -3…; si no, BC daría «Ya existe efecto».
    /// </summary>
    local procedure GetBillNo(RevoPayment: Record "Revo Payment"; DocumentNo: Code[20]): Code[20]
    var
        CustLedgerEntry: Record "Cust. Ledger Entry";
        BaseNo: Text;
        Candidate: Code[20];
        Suffix: Integer;
    begin
        BaseNo := Format(RevoPayment."Entry No.", 0, 9);
        Candidate := CopyStr(BaseNo, 1, MaxStrLen(Candidate));
        CustLedgerEntry.SetRange("Document Type", CustLedgerEntry."Document Type"::Bill);
        CustLedgerEntry.SetRange("Document No.", DocumentNo);
        Suffix := 1;
        repeat
            CustLedgerEntry.SetRange("Bill No.", Candidate);
            if CustLedgerEntry.IsEmpty() then
                exit(Candidate);
            Suffix += 1;
            Candidate := CopyStr(StrSubstNo(BillSuffixTok, BaseNo, Suffix), 1, MaxStrLen(Candidate));
        until Suffix > 99;
        exit(Candidate);
    end;

    /// <summary>
    /// Cobro de importe 0 que solo trae propina (el cliente pagó la propina aparte en el datáfono): sin línea de pago al
    /// cliente, porque no liquida nada de la factura; solo el efecto al cliente pasarela por la propina y la línea de la
    /// propina a la 465. Nº línea diario = la del efecto, para que Rehacer y Registrar cobros la reconozcan.
    /// </summary>
    local procedure CreateTipOnlyLines(var RevoPayment: Record "Revo Payment"; RevoHeader: Record "Revo Invoice Header"; RevoCenter: Record "Revo Center"; PayMethodMapping: Record "Revo Pay. Method Mapping"; GenJournalBatch: Record "Gen. Journal Batch"; TipAmount: Decimal)
    var
        RevoSetup: Record "Revo Setup";
        BaseLine: Record "Gen. Journal Line";
        LastGenJournalLine: Record "Gen. Journal Line";
        GatewayLineNo: Integer;
        TipLineNo: Integer;
    begin
        RevoSetup.GetSetup();
        if RevoSetup."Tip G/L Account No." = '' then
            Error(TipAccountMissingErr, RevoPayment."Payment Method", RevoPayment."Center Code");
        LastGenJournalLine.LockTable();
        LastGenJournalLine.SetRange("Journal Template Name", GenJournalBatch."Journal Template Name");
        LastGenJournalLine.SetRange("Journal Batch Name", GenJournalBatch.Name);
        if LastGenJournalLine.FindLast() then;

        // Línea base en memoria (no se inserta): da a las otras dos la fecha, el nº de documento y los textos.
        BaseLine.Init();
        BaseLine."Journal Template Name" := GenJournalBatch."Journal Template Name";
        BaseLine."Journal Batch Name" := GenJournalBatch.Name;
        BaseLine."Line No." := LastGenJournalLine."Line No.";
        BaseLine.SetUpNewLine(LastGenJournalLine, 0, true);
        BaseLine.Validate("Posting Date", GetPostingDate(RevoPayment, RevoHeader));
        if GenJournalBatch."No. Series" = '' then
            BaseLine."Document No." := RevoHeader."Sales Document No.";
        BaseLine."External Document No." := CopyStr(RevoHeader."Revo Invoice No.", 1, MaxStrLen(BaseLine."External Document No."));
        BaseLine.Comment := CopyStr(StrSubstNo(PaymentMethodTxt, RevoPayment."Payment Method"), 1, MaxStrLen(BaseLine.Comment));
        BaseLine.Amount := 0;
        if PayMethodMapping."Payment Method Code" <> '' then
            BaseLine."Payment Method Code" := PayMethodMapping."Payment Method Code";

        GatewayLineNo := InsertGatewayLine(BaseLine, PayMethodMapping."Gateway Customer No.", RevoCenter, RevoHeader, RevoPayment, TipAmount);
        TipLineNo := InsertTipLine(BaseLine, GatewayLineNo, RevoSetup."Tip G/L Account No.", RevoCenter, RevoHeader, RevoPayment, TipAmount);

        RevoPayment.Status := RevoPayment.Status::Created;
        RevoPayment."Journal Template Name" := GenJournalBatch."Journal Template Name";
        RevoPayment."Journal Batch Name" := GenJournalBatch.Name;
        RevoPayment."Journal Line No." := GatewayLineNo;
        RevoPayment."Gateway Journal Line No." := 0;
        RevoPayment."Tip Journal Line No." := TipLineNo;
        RevoPayment."Error Message" := '';
        RevoPayment."Processed At" := CurrentDateTime();
        RevoPayment.Modify(true);
    end;

    /// <summary>
    /// Volcado: si un cobro creado y sin registrar no está como lo crearía hoy la integración, hay que rehacerlo antes
    /// de registrarlo. Casos: la sección ya no tiene serie y la línea conserva un nº de la serie (G02001…, H2); el nº de
    /// efecto no es el nº de movimiento del cobro (los «1, 2…» del 13–15/11, H6); falta la propina o el cliente pasarela
    /// que ahora pide el mapeo; o el método pasó a Omitir.
    /// </summary>
    procedure NeedsRedo(RevoPayment: Record "Revo Payment"): Boolean
    var
        RevoHeader: Record "Revo Invoice Header";
        PayMethodMapping: Record "Revo Pay. Method Mapping";
        GenJournalBatch: Record "Gen. Journal Batch";
        GenJournalLine: Record "Gen. Journal Line";
        GatewayLine: Record "Gen. Journal Line";
        PaymentPoster: Codeunit "Revo Payment Poster";
        IsCreditMemo: Boolean;
        IsReversed: Boolean;
    begin
        if RevoPayment.Status <> RevoPayment.Status::Created then
            exit(false);
        if not RevoHeader.Get(RevoPayment."Header Entry No.") then
            exit(false);
        // Sin su línea en el diario: solo se rehace si la factura sigue sin cobrar (línea borrada a mano).
        if not PaymentPoster.FindOwnLine(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name", RevoPayment."Journal Line No.", RevoHeader."Revo Invoice No.", GenJournalLine) then
            exit(PaymentPoster.IsDocumentUnpaid(RevoPayment."Header Entry No."));
        if GenJournalBatch.Get(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name") then
            if (GenJournalBatch."No. Series" = '') and (GenJournalLine."Document No." <> RevoHeader."Sales Document No.") then
                exit(true);
        if RevoPayment."Gateway Journal Line No." <> 0 then
            if GatewayLine.Get(RevoPayment."Journal Template Name", RevoPayment."Journal Batch Name", RevoPayment."Gateway Journal Line No.") then
                if GatewayLine."Document Type" = GatewayLine."Document Type"::Bill then
                    if StrPos(GatewayLine."Bill No.", Format(RevoPayment."Entry No.", 0, 9)) <> 1 then
                        exit(true);
        if not PayMethodMapping.Get(RevoPayment."Center Code", RevoPayment."Payment Method") then
            exit(false);
        if PayMethodMapping."Mapping Action" = PayMethodMapping."Mapping Action"::Skip then
            exit(true);
        IsCreditMemo := RevoHeader."Sales Document Type" = RevoHeader."Sales Document Type"::"Credit Memo";
        IsReversed := (IsCreditMemo and (RevoPayment.Amount > 0)) or ((not IsCreditMemo) and (RevoPayment.Amount < 0));
        if (RevoPayment."Tip Journal Line No." = 0) and (GetTipToPost(RevoPayment, PayMethodMapping, IsCreditMemo, IsReversed) <> 0) then
            exit(true);
        if (PayMethodMapping."Gateway Customer No." <> '') and (RevoPayment.Amount <> 0) and (RevoPayment."Gateway Journal Line No." = 0) then
            exit(true);
        exit(false);
    end;

    /// <summary>«Factura nº - método (caja)», o «Abono …» si el documento Revo es un abono.</summary>
    local procedure GetPaymentDescription(RevoHeader: Record "Revo Invoice Header"; RevoPayment: Record "Revo Payment"): Text
    begin
        if RevoPayment.Cashier = '' then
            exit(GetGatewayDescription(RevoHeader, RevoPayment));
        if RevoHeader."Sales Document Type" = RevoHeader."Sales Document Type"::"Credit Memo" then
            exit(StrSubstNo(CrMemoPaymentDescriptionTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method", RevoPayment.Cashier));
        exit(StrSubstNo(PaymentDescriptionTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method", RevoPayment.Cashier));
    end;

    local procedure GetGatewayDescription(RevoHeader: Record "Revo Invoice Header"; RevoPayment: Record "Revo Payment"): Text
    begin
        if RevoHeader."Sales Document Type" = RevoHeader."Sales Document Type"::"Credit Memo" then
            exit(StrSubstNo(CrMemoGatewayDescriptionTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method"));
        exit(StrSubstNo(GatewayDescriptionTxt, RevoHeader."Revo Invoice No.", RevoPayment."Payment Method"));
    end;

    local procedure GetPostingDate(RevoPayment: Record "Revo Payment"; RevoHeader: Record "Revo Invoice Header"): Date
    begin
        if RevoPayment."Payment Date" > RevoHeader."Invoice Date" then
            exit(RevoPayment."Payment Date");
        exit(RevoHeader."Invoice Date");
    end;

    local procedure MarkSkipped(var RevoPayment: Record "Revo Payment"; Reason: Text)
    begin
        RevoPayment.Status := RevoPayment.Status::Skipped;
        RevoPayment."Error Message" := CopyStr(Reason, 1, MaxStrLen(RevoPayment."Error Message"));
        RevoPayment."Processed At" := CurrentDateTime();
        RevoPayment.Modify(true);
    end;

    [IntegrationEvent(false, false)]
    local procedure OnBeforeInsertGenJournalLine(var GenJournalLine: Record "Gen. Journal Line"; RevoPayment: Record "Revo Payment"; RevoInvoiceHeader: Record "Revo Invoice Header")
    begin
    end;
}
