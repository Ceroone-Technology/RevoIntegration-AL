enum 50406 "Revo Sync Run Type"
{
    Extensible = false;
    Caption = 'Tipo ejecución Revo';

    value(0; Daily) { Caption = 'Diaria'; }
    value(1; Relaunch) { Caption = 'Relanzar día'; }
    value(2; BulkPost) { Caption = 'Volcado'; }
}
