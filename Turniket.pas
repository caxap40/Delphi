// Управление турникетом посредством контроллера
// ОВЕН МК110-224.8Д(ДН).4Р

unit Turniket;

{$DEFINE CONTROL_BY_MASK}

interface

uses
  Winapi.Windows, System.SysUtils, System.IniFiles, System.Diagnostics,
  IdTCPServer, IdContext, IdCustomTCPServer, IdCustomHTTPServer, IdHTTPServer;

type
  TTurniket = class(TObject)
  private
    _Base_Addr: Word;
{$IFDEF CONTROL_BY_MASK}
    _Mask_Out_reg, _Mask_In_reg: Word;
    _UnlockA_bit, _UnlockB_bit, _Stop_bit, _FireAlarm_bit: Byte;
    _PassA_bit, _PassB_bit, _Ready_bit, _DetOut_bit: Byte;
{$ELSE}
    _UnlockA_reg, _UnlockB_reg, _Stop_reg, _FireAlarm_reg: Word;
    _PassA_reg, _PassB_reg, _Ready_reg, _DetOut_reg: Word;
{$ENDIF}
    _ComPort_Name: String;
    _DCB: DCB;
    _TimeOuts: COMMTIMEOUTS;
    _Port: THandle;
    _Connected: Boolean;
    _Max_Pass_Time: Integer;
    function PurgeComm(): Boolean;
    function ReadCofig(Ini_FName: String): Boolean;
    function WriteSingleRegister(RegAddr, Value: Word): Boolean;
    function ReadHoldingRegisters(StartAddr: Word; var Data: array of Word): Boolean;
//    function ReadInputRegisters(StartAddr: Word; var Data: array of Word): Boolean;
    function CalculateCRC(const Data: array of Byte; Len: Word): Word;
{$IFDEF CONTROL_BY_MASK}
    function SetStateMask(Mask: Word): Boolean;
    function GetStateMask(Out: Boolean; var Value: Word): Boolean;
{$ENDIF}
    procedure OnClientConnect(AContext: TIdContext);
    procedure OnClientDisconnect(AContext: TIdContext);
    procedure OnClientExecute(AContext: TIdContext);
    procedure OnHTTPClientConnect(AContext: TIdContext);
    procedure OnHTTPClientDisconnect(AContext: TIdContext);
    procedure HTTPServerCommandGet(AContext: TIdContext; ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
  public
    ServerSocket: TIdTCPServer;
    HTTPServer: TIdHTTPServer;

    constructor Create(); reintroduce; overload;
    destructor Destroy; override;
    function Init(Ini_FName: String): Boolean;
    function Open(): Boolean;
    function Close(): Boolean;
{$IFDEF CONTROL_BY_MASK}
    function ResetState(): Boolean;
    function SetState(Signal: Word; On: Boolean): Boolean;
    function GetState(Signal: Word; var On: Boolean): Boolean;
{$ELSE}
    function SetState(Signal: Word; On: Boolean): Boolean;
    function GetState(Signal: Word; var On: Boolean): Boolean;
    function GetStates(StartRegister: Word; var Data: array of Word): Boolean;
{$ENDIF}
    function Enable_One(Direction: Boolean): Boolean;
    function Enable_Two(): Boolean;
//    function WriteSingleRegister(RegAddr, Value: Word): Boolean;
//    function ReadHoldingRegisters(StartAddr: Word; var Data: array of Word): Boolean;
  end;

const
{$IFDEF CONTROL_BY_MASK}
//  Направление прохода
  OUTPUT = True;
  INPUT = False;
{$ENDIF}
  READ_TIMEOUT = 200;
  MB_READ_COILS = $01;
  MB_READ_DISCRETE_INPUTS = $02;
  MB_READ_HOLDING_REGISTERS = $03;
  MB_READ_INPUT_REGISTERS = $04;
  MB_WRITE_SINGLE_COIL = $05;
  MB_WRITE_SINGLE_REGISTER = $06;

//  Типы сигналов
  UNLOCK_A = 0;
  UNLOCK_B = 1;
  STOP = 2;
  FIRE_ALARM = 3;

  PASS_A = 10;
  PASS_B = 11;
  READY = 12;
  DET_OUT = 13;

implementation

// ------------------- Открываем только в одну сторону ---------------------- //
function TTurniket.Enable_One(Direction: Boolean): Boolean;
var
  i, phase: Integer;
  state, state1: Boolean;
  w, signal: Word;
  SW1, SW2: TStopwatch;
begin
  Result := False;
  phase := 1;

  if not GetState(READY, state) or state then  Exit;

  SW1 := TStopwatch.StartNew;

  if Direction then  Signal := UNLOCK_B
  else               Signal := UNLOCK_A;
  if not SetState(Signal, True) then  Exit;           // не удалось установить состояние

  i := _Max_Pass_Time*1000-150;

  repeat
    SW2 := TStopwatch.StartNew;
      if not GetState(Signal+10, state1) then begin   // не удалось получить состояние
     SetState(Signal, False);
     Exit;
    end;
    SW2.Stop;
    Writeln('SetState, ms = '+SW1.ElapsedMilliseconds.ToString + '     GetState, ms = '+SW2.ElapsedMilliseconds.ToString);

//    GetStateMask(INPUT, w);     Writeln(IntToStr(w)+' i='+IntToStr(i));
    case phase of
      1:  if state1 then begin
            SetState(Signal, False);
            Inc(phase);
          end;
      2:  if not state1 then begin
            Result := True;
            Break;
          end;
    end;
//    Sleep(2);
    Dec(i, 20);
  until i <= 0;

  SetState(Signal, False);
end;

// ---------------------- Открываем во все стороны -------------------------- //
function TTurniket.Enable_Two(): Boolean;
var
  i: Integer;
  stateR, stateA, stateB: Boolean;
begin
  Result := False;

  if not GetState(READY, stateR) or stateR then  Exit;

  if not SetState(UNLOCK_A, True) or
     not SetState(UNLOCK_B, True) then  Exit;         // не удалось установить состояние

  for i := _Max_Pass_Time*10 downto 0 do begin
    if not GetState(PASS_A, stateA) or not GetState(PASS_B, stateB) then  Exit;
    if stateA or stateB then begin
      Result := True;
      Break;
    end;
    Sleep(100);
  end;

  SetState(UNLOCK_A, False);
  SetState(UNLOCK_B, False);
end;

// -------------------------------------------------------------------------- //
constructor TTurniket.Create();
begin
  inherited;
  _Port := INVALID_HANDLE_VALUE;
  _ComPort_Name := 'EMPTY';
  _Connected := False;
end;

{$IFDEF CONTROL_BY_MASK}
// -------------------------------------------------------------------------- //
function TTurniket.ResetState(): Boolean;
begin
  Result := False;
  try
    Result := SetStateMask(0);
  except
    on E: Exception do  raise Exception.Create('Ошибка сброса состояния турникета:'#10+E.Message);
  end;
end;

// -------------------------------------------------------------------------- //
function TTurniket.SetState(Signal: Word; On: Boolean): Boolean;
var
  Mask, Bit: Word;
begin
  Result := False;

  if not GetStateMask(OUTPUT, Mask) then  Exit;

  case Signal of
    UNLOCK_A:   Bit := _UnlockA_bit;
    UNLOCK_B:   Bit := _UnlockB_bit;
    STOP:       Bit := _Stop_bit;
    FIRE_ALARM: Bit := _FireAlarm_bit;
  end;

  if On then  Mask := Mask or (1 shl Bit)
  else  Mask := Mask and (254 shl Bit);

  Result := SetStateMask(Mask);
end;

// -------------------------------------------------------------------------- //
function TTurniket.SetStateMask(Mask: Word): Boolean;
begin
  Result := False;
  try
    Result := WriteSingleRegister(_Mask_Out_reg, Mask);
    Sleep(100);
  except
    on E: Exception do  raise Exception.Create('Ошибка подачи команды управления:'#10 + E.Message);
  end;
end;

// -------------------------------------------------------------------------- //
function TTurniket.GetState(Signal: Word; var On: Boolean): Boolean;
var data: Word;
begin
  Result := False;

  if not GetStateMask(Signal < 10, data) then  Exit;  // Signal < 10 для выходного регистра

  case Signal of
    UNLOCK_A:   On := data and (1 shl _UnlockA_bit) = 1;
    UNLOCK_B:   On := data and (1 shl _UnlockB_bit) = 1;
    STOP:       On := data and (1 shl _Stop_bit) = 1;
    FIRE_ALARM: On := data and (1 shl _FireAlarm_bit) = 1;
    PASS_A:  On := data and (1 shl _PassA_bit) = 0;
    PASS_B:  On := data and (1 shl _PassB_bit) = 0;
//    READY:   On := True;
    READY:   On := data and (1 shl _Ready_bit) = 0;
    DET_OUT: On := data and (1 shl _DetOut_bit) = 0;
    else  Exit;
  end;
  Result := True;
end;

// -------------------------------------------------------------------------- //
function TTurniket.GetStateMask(Out: Boolean; var Value: Word): Boolean;
begin
  Result := False;
  if Out then  Result := ReadHoldingRegisters(_Mask_Out_reg, Value)
  else  Result := ReadHoldingRegisters(_Mask_In_reg, Value);
end;

{$ELSE}
// -------------------------------------------------------------------------- //
function TTurniket.SetState(Signal: Word; On: Boolean): Boolean;
var Value: Word;
begin
  Result := False;

  if On then  Value := 1000
  else  Value := 0;

  try
    case Signal of
      UNLOCK_A:   Result := WriteSingleRegister(_UnlockA_reg, Value);
      UNLOCK_B:   Result := WriteSingleRegister(_UnlockB_reg, Value);
      STOP:       Result := WriteSingleRegister(_Stop_reg, Value);
      FIRE_ALARM: Result := WriteSingleRegister(_FireAlarm_reg, Value);
      else  Exit;
//      else Result := WriteSingleRegister(Signal, Value);
    end;
  except
    on E: Exception do  raise Exception.Create('Ошибка подачи команды управления:'#10 + E.Message);
  end;
end;

// -------------------------------------------------------------------------- //
function TTurniket.GetState(Signal: Word; var On: Boolean): Boolean;
var
  data: Word;
begin
  Result := False;

  case Signal of
    UNLOCK_A:   begin
                  if not ReadHoldingRegisters(_UnlockA_reg, data) then  Exit;
                  On := data = 1000;
                end;
    UNLOCK_B:   begin
                  if not ReadHoldingRegisters(_UnlockB_reg, data) then  Exit;
                  On := data = 1000;
                end;
    STOP:       begin
                  if not ReadHoldingRegisters(_Stop_reg, data) then  Exit;
                  On := data = 1000;
                end;
    FIRE_ALARM: begin
                  if not ReadHoldingRegisters(_FireAlarm_reg, data) then  Exit;
                  On := data = 1000;
                end;
    PASS_A:   begin
                if not ReadHoldingRegisters(_PassA_reg, data) then  Exit;
                On := data > 0;
              end;
    PASS_B:   begin
                if not ReadHoldingRegisters(_PassB_reg, data) then  Exit;
                On := data > 0;
              end;
    READY:    begin
                if not ReadHoldingRegisters(_Ready_reg, data) then  Exit;
                On := True; //data > 0;
              end;
    DET_OUT:  begin
                if not ReadHoldingRegisters(_DetOut_reg, data) then  Exit;
                On := data > 0;
              end;
    else  Exit;
  end;

  Result := True;
end;

// -------------------------------------------------------------------------- //
function TTurniket.GetStates(StartRegister: Word; var Data: array of Word): Boolean;
begin
  Result := ReadHoldingRegisters(StartRegister, Data);
end;

{$ENDIF}
// -------------------------------------------------------------------------- //
function TTurniket.ReadCofig(Ini_FName: String): Boolean;
var
  IniFile: TMemIniFile;
  ComNumber: Integer;
begin
  Result := false;
  try
    try
      if not FileExists(Ini_FName) then  raise Exception.Create('Не найден файл конфигурации!');

      IniFile := TMemIniFile.Create(Ini_FName);

      ComNumber := IniFile.ReadInteger('COM_Port', 'PortNumber', 0);
      if ComNumber > 0 then  _ComPort_Name := 'COM' + IntToStr(ComNumber)
      else  raise Exception.Create('Неверный номер порта!');

      _Max_Pass_Time := IniFile.ReadInteger('Main', 'MaxPassTime', -1);
      if _Max_Pass_Time < 0 then  raise Exception.Create('Неверный таймаут для прохода турникета!');

      _Base_Addr := IniFile.ReadInteger('Module', 'Base_Addr', -1);
      if _Base_Addr < 0 then  raise Exception.Create('Неверный адрес устройства!');

{$IFDEF CONTROL_BY_MASK}
      _Mask_Out_reg := IniFile.ReadInteger('Turniket', 'Mask_Out_Register', -1);
      _Mask_In_reg := IniFile.ReadInteger('Turniket', 'Mask_In_Register', -1);
      if (_Mask_Out_reg < 0) or (_Mask_In_reg < 0) then  raise Exception.Create('Неверный номер регистра битовой маски!');

      _UnlockA_bit := IniFile.ReadInteger('Turniket', 'UnlockA_Bit', -1);
      _UnlockB_bit := IniFile.ReadInteger('Turniket', 'UnlockB_Bit', -1);
      _Stop_bit := IniFile.ReadInteger('Turniket', 'Stop_Bit', -1);
      _FireAlarm_bit := IniFile.ReadInteger('Turniket', 'FireAlarm_Bit', -1);
      if (_UnlockA_bit < 0) or (_UnlockB_bit < 0) or (_Stop_bit < 0) or (_FireAlarm_bit < 0) then
        raise Exception.Create('Неверный номер бита выхода Modbus!');

      _PassA_bit := IniFile.ReadInteger('Turniket', 'PassA_Bit', -1);
      _PassB_bit := IniFile.ReadInteger('Turniket', 'PassB_Bit', -1);
      _Ready_bit := IniFile.ReadInteger('Turniket', 'Ready_Bit', -1);
      _DetOut_bit := IniFile.ReadInteger('Turniket', 'DetOut_Bit', -1);
      if (_PassA_bit < 0) or (_PassB_bit < 0) or (_Ready_bit < 0) or (_DetOut_bit < 0) then
        raise Exception.Create('Неверный номер бита входа Modbus!');
{$ELSE}
      _UnlockA_reg := IniFile.ReadInteger('Turniket', 'UnlockA_Register', -1);
      _UnlockB_reg := IniFile.ReadInteger('Turniket', 'UnlockB_Register', -1);
      _Stop_reg := IniFile.ReadInteger('Turniket', 'Stop_Register', -1);
      _FireAlarm_reg := IniFile.ReadInteger('Turniket', 'FireAlarm_Register', -1);
      if (_UnlockA_reg < 0) or (_UnlockB_reg < 0) or (_Stop_reg < 0) or (_FireAlarm_reg < 0) then
        raise Exception.Create('Неверный номер регистра выходов Modbus!');

      _PassA_reg := IniFile.ReadInteger('Turniket', 'PassA_Register', -1);
      _PassB_reg := IniFile.ReadInteger('Turniket', 'PassB_Register', -1);
      _Ready_reg := IniFile.ReadInteger('Turniket', 'Ready_Register', -1);
      _DetOut_reg := IniFile.ReadInteger('Turniket', 'DetOut_Register', -1);
      if (_PassA_reg < 0) or (_PassB_reg < 0) or (_Ready_reg < 0) or (_DetOut_reg < 0) then
        raise Exception.Create('Неверный номер регистра входов Modbus!');
{$ENDIF}

      Result := True;
    except
      on E: Exception do  raise Exception.Create('Ошибка чтения конфигурации:'#10+E.Message);
    end;

  finally
    IniFile.Free;
  end;
end;

// -------------- Открытие портов для управления турникетом ----------------- //
// -------------- и внешнего управления по TCP|IP --------------------------- //
function TTurniket.Open(): Boolean;
begin
  Result := False;
  try
    _Port := CreateFile(PChar('\\.\' + _ComPort_Name), GENERIC_READ or GENERIC_WRITE, 0, nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);

    if _Port = INVALID_HANDLE_VALUE then
      raise Exception.Create('Не удалось открыть COM-порт '''+ _ComPort_Name + ''':'#10 + SysErrorMessage(GetLastError));
    _Connected := True;

    if not GetCommState(_Port, _DCB) then begin
      Close();
      raise Exception.Create('Не удалось получить состояние COM-порта:'#10 + SysErrorMessage(GetLastError));
    end;

    _DCB.BaudRate := CBR_9600;
    _DCB.Parity := NOPARITY;
    _DCB.ByteSize := 8;
    _DCB.StopBits := ONESTOPBIT;

    if not SetCommState(_Port, _DCB) then begin
      Close();
      raise Exception.Create('Не удалось установить состояние COM-порта:'#10 + SysErrorMessage(GetLastError));
    end;

    if not GetCommTimeouts(_Port, _TimeOuts) then begin
       Close();
       raise Exception.Create('Не удалось получить таймауты COM-порта:'#10 + SysErrorMessage(GetLastError));
    end;

    _TimeOuts.ReadIntervalTimeout := MAXWORD;
    _TimeOuts.ReadTotalTimeoutMultiplier := 0;
    _TimeOuts.ReadTotalTimeoutConstant := READ_TIMEOUT;
    _TimeOuts.WriteTotalTimeoutMultiplier := 0;
    _TimeOuts.WriteTotalTimeoutConstant := READ_TIMEOUT;
    {_TimeOuts.ReadIntervalTimeout := 20;
    _TimeOuts.ReadTotalTimeoutConstant := 70;
    _TimeOuts.ReadIntervalTimeout := 20;
    _TimeOuts.ReadIntervalTimeout := 20;}

    if not SetCommTimeouts(_Port, _TimeOuts) then begin
      Close();
      raise Exception.Create('Не удалось установить таймауты COM-порта:'#10 + SysErrorMessage(GetLastError));
    end;

    if not PurgeComm() then begin
      Close();
      Exit;
    end;

    ServerSocket := TIdTCPServer.Create(nil);
    try
      ServerSocket.DefaultPort := 6789; // Задаем порт для прослушивания
      ServerSocket.OnConnect := OnClientConnect;
      ServerSocket.OnDisconnect := OnClientDisconnect;
      ServerSocket.OnExecute := OnClientExecute;
      ServerSocket.Active := True;

    except
      on E: Exception do  raise Exception.Create('Ошибка открытия TCP-порта:'#10 + E.Message);
    end;

    HTTPServer := TIdHTTPServer.Create(nil);
    try
      HTTPServer.DefaultPort := 6788; // Задаем порт для прослушивания
      HTTPServer.OnConnect := OnHTTPClientConnect;
      HTTPServer.OnDisconnect := OnHTTPClientDisconnect;
      HTTPServer.OnCommandGet := HTTPServerCommandGet;
      HTTPServer.Active := True;

    except
      on E: Exception do  raise Exception.Create('Ошибка открытия TCP-порта:'#10 + E.Message);
    end;

    Result := True;
  except
    on E: Exception do  raise Exception.Create('Ошибка открытия COM-порта:'#10 + E.Message);
  end;
end;

// -------------------------------------------------------------------------- //
procedure TTurniket.OnClientConnect(AContext: TIdContext);
begin
  Writeln('Подключился клиент');
end;

// -------------------------------------------------------------------------- //
procedure TTurniket.OnClientDisconnect(AContext: TIdContext);
begin
  Writeln('Клиент отключился');
end;

// -------------------------------------------------------------------------- //
procedure TTurniket.OnClientExecute(AContext: TIdContext);
var
  s: String;
  c: Char;
begin
  if AContext.Connection.IOHandler.InputBuffer.Size > 0 then
  begin
    s := AContext.Connection.IOHandler.ReadLn;
    Writeln('Получено: ' + s);
    if s = 'in' then Enable_One(INPUT);
    if s = 'out' then Enable_One(OUTPUT);
//    AContext.Connection.IOHandler.WriteLn('Server received your message');
  end;
end;

// -------------------------------------------------------------------------- //
procedure TTurniket.OnHTTPClientConnect(AContext: TIdContext);
begin
  Writeln('HTTP Подключился клиент');
end;

// -------------------------------------------------------------------------- //
procedure TTurniket.OnHTTPClientDisconnect(AContext: TIdContext);
begin
  Writeln('HTTP Клиент отключился');
end;

// -------------------------------------------------------------------------- //
procedure TTurniket.HTTPServerCommandGet(AContext: TIdContext; ARequestInfo: TIdHTTPRequestInfo; AResponseInfo: TIdHTTPResponseInfo);
begin
  if ARequestInfo.Document = '/' then begin
    Writeln('Получен запрос с параметром '''+ARequestInfo.Params[0]+'''');
    if ARequestInfo.Params[0] = 'direction=in' then  Enable_One(INPUT);
    if ARequestInfo.Params[0] = 'direction=out' then  Enable_One(OUTPUT);
  end;
end;

// -------------------------------------------------------------------------- //
function TTurniket.Close(): Boolean;
begin
  ServerSocket.Free;
  HTTPServer.Free;
  Result := CloseHandle(_Port);
  _Port := INVALID_HANDLE_VALUE;
  _Connected := False;
end;

// -------------------------------------------------------------------------- //
function TTurniket.Init(Ini_FName: String): Boolean;
begin
  Result := ReadCofig(Ini_FName);
end;

// ------------------------------------------------------------------------- //
function TTurniket.WriteSingleRegister(RegAddr, Value: Word): Boolean;
var
  Request, Response: array[0..7] of Byte;
  CRC: Word;
  BytesWritten, BytesRead: DWORD;
begin
  Result := False;

  if not _Connected then  Exit;

  try
    {
      Код записи в регистр
    }
    Result := True;
  except
    on E: Exception do  raise Exception.Create('Ошибка записи в регистр:'#10 + E.Message);
  end;
end;

// -------------------------------------------------------------------------- //
function TTurniket.ReadHoldingRegisters(StartAddr: Word; var Data: array of Word): Boolean;
var
  Request: array[0..7] of Byte;
  Response: array of Byte;
  BytesWritten, BytesRead, i: DWORD;
  CRC: Word;
begin
  Result := False;

  if not _Connected then  Exit;

  try
    {
      Код чтения Holding регистров
    }

    Result := True;
  except
    on E: Exception do  raise Exception.Create('Ошибка чтения Holding регистров:'#10 + E.Message);
  end;
end;

// -------------------------------------------------------------------------- //
{function TTurniket.ReadInputRegisters(StartAddr: Word; var Data: array of Word): Boolean;
var
  Request: array[0..7] of Byte;
  Response: array of Byte;
  BytesRead, i: DWORD;
  CRC: Word;
begin
  Result := False;

  if not _Connected then  Exit;

  try

    if not WriteFile(_Port, Request, 8, BytesRead, nil) or (BytesRead <> 8) then
      raise Exception.Create('Ошибка записи в COM-порт:'#10 + SysErrorMessage(GetLastError));

    SetLength(Response, 5 + 2 * (High(Data)+1));
    if not ReadFile(_Port, Response[0], Length(Response), BytesRead, nil) or (BytesRead <> Length(Response))  then
      raise Exception.Create('Ошибка чтения COM-порта:'#10 + SysErrorMessage(GetLastError));

    CRC := CalculateCRC(Response, BytesRead - 2);
    if (Lo(CRC) <> Response[BytesRead - 2]) or (Hi(CRC) <> Response[BytesRead - 1]) then
      raise Exception.Create('Ошибка контрольной суммы считанных данных');

//    if (Response[0] <> _Base_Addr) or (Response[1] <> MB_READ_HOLDING_REGISTERS) then
//      Exit;

//    SetLength(Data, Count);
    for i := 0 to High(Data) do
      Data[i] := (Response[2 * i + 3] shl 8) or Response[2 * i + 4];

    Result := True;
  except
    on E: Exception do  raise Exception.Create('Ошибка чтения Input регистров:'#10 + E.Message);
  end;
end;}

// -------------------------------------------------------------------------- //
function TTurniket.PurgeComm(): Boolean;
begin
  Result := False;
  if not Winapi.Windows.PurgeComm(_Port, PURGE_RXCLEAR or PURGE_TXCLEAR or PURGE_RXABORT or PURGE_TXABORT) then begin
     raise Exception.Create('Не удалось очистить COM-порт:'#10 + SysErrorMessage(GetLastError));
  end;
  Result := True;
end;
// ------------------------------------------------------------------------- //
function TTurniket.CalculateCRC(const Data: array of Byte; Len: Word): Word;
var
  i, j: Integer;
  CRC: Word;
begin
  CRC := $FFFF;
  for i := 0 to Len-1 do
  begin
    CRC := CRC xor Byte(Data[i]);
    for j := 1 to 8 do
    begin
      if (CRC and $0001) <> 0 then
        CRC := (CRC shr 1) xor $A001
      else
        CRC := CRC shr 1;
    end;
  end;
  Result := CRC;
end;

// ------------------------------------------------------------------------- //
destructor TTurniket.Destroy;
begin
  if _Connected then  Close();
  inherited;
end;


end.
