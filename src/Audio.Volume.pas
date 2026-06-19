unit Audio.Volume;

// Windows Core Audio(WASAPI) 기반 볼륨 제어 + 외부 변경 통지 수신
//
// 두 가지 볼륨을 동일한 인터페이스(IVolumeControl)로 제어한다.
//   - 마스터 볼륨: 기본 출력 장치 전체 볼륨 (IAudioEndpointVolume)
//   - 앱 볼륨    : 현재 프로세스의 오디오 세션 볼륨 (ISimpleAudioVolume) — 볼륨 믹서에 앱별로 뜨는 그 볼륨
//
// 공통 기능:
//   - OS 볼륨 믹서·키보드 볼륨키 등 외부 변경을 콜백으로 받아 OnVolumeChanged/OnMuteChanged 로 통지
//   - 콜백은 오디오 시스템 스레드에서 호출되므로 UI 갱신은 TThread.Queue 로 메인 스레드에 위임
//   - 자기 변경과 외부 변경은 EventContext GUID 로 구분(이벤트의 AExternal)
//   - NotifyDelayMs > 0 이면 debounce: 변경이 멈춘 뒤 최종값만 한 번 통지(중간 단계 생략)
//
// Windows Vista 이상. VCL 애플리케이션은 메인 스레드 COM 이 이미 초기화되어 있다.

interface

type
  /// <summary>볼륨이 변경될 때 발생하는 이벤트.</summary>
  /// <param name="APercent">변경된 볼륨(0~100).</param>
  /// <param name="AExternal">외부(OS·다른 앱)에서 바뀐 경우 True, 본 객체가 바꾼 경우 False.</param>
  TVolumeChangeEvent = procedure(Sender: TObject; APercent: Integer; AExternal: Boolean) of object;

  /// <summary>뮤트 상태가 변경될 때 발생하는 이벤트.</summary>
  /// <param name="AMuted">변경된 뮤트 상태.</param>
  /// <param name="AExternal">외부에서 바뀐 경우 True, 본 객체가 바꾼 경우 False.</param>
  TMuteChangeEvent = procedure(Sender: TObject; AMuted: Boolean; AExternal: Boolean) of object;

  /// <summary>볼륨(마스터/앱)을 제어하고 외부 변경을 통지하는 공통 인터페이스.</summary>
  IVolumeControl = interface
    ['{D4A3F1B0-2C8E-4A55-9E37-1B6F0C2D8A91}']
    function  GetMute: Boolean;
    function  GetNotifyDelayMs: Cardinal;
    function  GetOnMuteChanged: TMuteChangeEvent;
    function  GetOnVolumeChanged: TVolumeChangeEvent;
    function  GetVolume: Integer;
    procedure SetMute(const AValue: Boolean);
    procedure SetNotifyDelayMs(const AValue: Cardinal);
    procedure SetOnMuteChanged(const AValue: TMuteChangeEvent);
    procedure SetOnVolumeChanged(const AValue: TVolumeChangeEvent);
    procedure SetVolume(const AValue: Integer);

    /// <summary>현재 뮤트 상태. 설정하면 즉시 적용된다.</summary>
    property Mute: Boolean read GetMute write SetMute;
    /// <summary>볼륨(0~100). 범위를 벗어난 값은 0~100 으로 클램프된다.</summary>
    property Volume: Integer read GetVolume write SetVolume;
    /// <summary>변경 통지 debounce 유휴 시간(밀리초). 0 이면 즉시 통지, 0 보다 크면
    /// 변경이 멈추고 이 시간만큼 추가 변경이 없을 때 최종값으로 한 번만 통지한다.</summary>
    property NotifyDelayMs: Cardinal read GetNotifyDelayMs write SetNotifyDelayMs;

    /// <summary>볼륨이 변경될 때(외부 변경 포함) 메인 스레드에서 발생한다.</summary>
    property OnVolumeChanged: TVolumeChangeEvent read GetOnVolumeChanged write SetOnVolumeChanged;
    /// <summary>뮤트 상태가 변경될 때(외부 변경 포함) 메인 스레드에서 발생한다.</summary>
    property OnMuteChanged: TMuteChangeEvent read GetOnMuteChanged write SetOnMuteChanged;
  end;

/// <summary>기본 출력 장치의 마스터 볼륨 제어 인스턴스를 생성합니다.</summary>
/// <returns>마스터 볼륨 제어 인터페이스.</returns>
/// <exception cref="EOleSysError">오디오 엔드포인트 초기화/콜백 등록 실패 시 발생.</exception>
function CreateMasterVolume: IVolumeControl;

/// <summary>현재 프로세스의 오디오 세션(앱) 볼륨 제어 인스턴스를 생성합니다.</summary>
/// <returns>앱 볼륨 제어 인터페이스.</returns>
/// <exception cref="EOleSysError">세션 매니저 초기화/콜백 등록 실패 시 발생.</exception>
function CreateAppVolume: IVolumeControl;

implementation

{$REGION 'uses'}
uses
  System.SysUtils,
  System.Classes,
  System.SyncObjs,
  System.Win.ComObj,
  Winapi.Windows,
  Winapi.Messages,
  Winapi.ActiveX;
{$ENDREGION}

const
  CLSID_MMDeviceEnumerator: TGUID = '{BCDE0395-E52F-467C-8E3D-C4579291692E}';
  IID_IAudioEndpointVolume: TGUID = '{5CDF2C82-841E-4546-9722-0CF74078229A}';
  IID_IAudioSessionManager: TGUID = '{BFA971F1-4D5E-40BB-935E-967039BFBEE4}';

  // EDataFlow
  E_RENDER = 0;
  // ERole
  E_CONSOLE = 0;

  // debounce 타이머 식별자(메시지 윈도우 단위로 유일)
  VOLUME_TIMER_ID = 1;

type
  // Core Audio 가 OnNotify 로 전달하는 마스터 볼륨 변경 정보 구조체
  PAudioVolumeNotificationData = ^TAudioVolumeNotificationData;
  TAudioVolumeNotificationData = record
    guidEventContext: TGUID;
    bMuted: BOOL;
    fMasterVolume: Single;
    nChannels: UINT;
    afChannelVolumes: array[0..0] of Single;
  end;

  IAudioEndpointVolumeCallback = interface(IUnknown)
    ['{657804FA-D6AD-4496-8A60-352752AF4F89}']
    function OnNotify(pNotify: Pointer): HRESULT; stdcall;
  end;

  // 메서드 순서는 vtable 순서와 정확히 일치해야 함(사용하지 않는 메서드도 모두 선언)
  IAudioEndpointVolume = interface(IUnknown)
    ['{5CDF2C82-841E-4546-9722-0CF74078229A}']
    function RegisterControlChangeNotify(pNotify: IAudioEndpointVolumeCallback): HRESULT; stdcall;
    function UnregisterControlChangeNotify(pNotify: IAudioEndpointVolumeCallback): HRESULT; stdcall;
    function GetChannelCount(out pnChannelCount: UINT): HRESULT; stdcall;
    function SetMasterVolumeLevel(fLevelDB: Single; pguidEventContext: PGUID): HRESULT; stdcall;
    function SetMasterVolumeLevelScalar(fLevel: Single; pguidEventContext: PGUID): HRESULT; stdcall;
    function GetMasterVolumeLevel(out pfLevelDB: Single): HRESULT; stdcall;
    function GetMasterVolumeLevelScalar(out pfLevel: Single): HRESULT; stdcall;
    function SetChannelVolumeLevel(nChannel: UINT; fLevelDB: Single; pguidEventContext: PGUID): HRESULT; stdcall;
    function SetChannelVolumeLevelScalar(nChannel: UINT; fLevel: Single; pguidEventContext: PGUID): HRESULT; stdcall;
    function GetChannelVolumeLevel(nChannel: UINT; out pfLevelDB: Single): HRESULT; stdcall;
    function GetChannelVolumeLevelScalar(nChannel: UINT; out pfLevel: Single): HRESULT; stdcall;
    function SetMute(bMute: BOOL; pguidEventContext: PGUID): HRESULT; stdcall;
    function GetMute(out pbMute: BOOL): HRESULT; stdcall;
    function GetVolumeStepInfo(out pnStep: UINT; out pnStepCount: UINT): HRESULT; stdcall;
    function VolumeStepUp(pguidEventContext: PGUID): HRESULT; stdcall;
    function VolumeStepDown(pguidEventContext: PGUID): HRESULT; stdcall;
    function QueryHardwareSupport(out pdwHardwareSupportMask: DWORD): HRESULT; stdcall;
    function GetVolumeRange(out pflVolumeMindB, pflVolumeMaxdB, pflVolumeIncrementdB: Single): HRESULT; stdcall;
  end;

  ISimpleAudioVolume = interface(IUnknown)
    ['{87CE5498-68D6-44E5-9215-6DA47EF883D8}']
    function SetMasterVolume(fLevel: Single; EventContext: PGUID): HRESULT; stdcall;
    function GetMasterVolume(out pfLevel: Single): HRESULT; stdcall;
    function SetMute(bMute: BOOL; EventContext: PGUID): HRESULT; stdcall;
    function GetMute(out pbMute: BOOL): HRESULT; stdcall;
  end;

  IAudioSessionEvents = interface(IUnknown)
    ['{24918ACC-64B3-37C1-8CA9-74A66E9957A8}']
    function OnDisplayNameChanged(NewDisplayName: PWideChar; EventContext: PGUID): HRESULT; stdcall;
    function OnIconPathChanged(NewIconPath: PWideChar; EventContext: PGUID): HRESULT; stdcall;
    function OnSimpleVolumeChanged(NewVolume: Single; NewMute: BOOL; EventContext: PGUID): HRESULT; stdcall;
    function OnChannelVolumeChanged(ChannelCount: DWORD; NewChannelVolumeArray: PSingle; ChangedChannel: DWORD; EventContext: PGUID): HRESULT; stdcall;
    function OnGroupingParamChanged(NewGroupingParam: PGUID; EventContext: PGUID): HRESULT; stdcall;
    function OnStateChanged(NewState: DWORD): HRESULT; stdcall;
    function OnSessionDisconnected(DisconnectReason: DWORD): HRESULT; stdcall;
  end;

  IAudioSessionControl = interface(IUnknown)
    ['{F4B1A599-7266-4319-A8CA-E70ACB11E8CD}']
    function GetState(out pRetVal: DWORD): HRESULT; stdcall;
    function GetDisplayName(out pRetVal: PWideChar): HRESULT; stdcall;
    function SetDisplayName(Value: PWideChar; EventContext: PGUID): HRESULT; stdcall;
    function GetIconPath(out pRetVal: PWideChar): HRESULT; stdcall;
    function SetIconPath(Value: PWideChar; EventContext: PGUID): HRESULT; stdcall;
    function GetGroupingParam(out pRetVal: TGUID): HRESULT; stdcall;
    function SetGroupingParam(Override: PGUID; EventContext: PGUID): HRESULT; stdcall;
    function RegisterAudioSessionNotification(NewNotifications: IAudioSessionEvents): HRESULT; stdcall;
    function UnregisterAudioSessionNotification(NewNotifications: IAudioSessionEvents): HRESULT; stdcall;
  end;

  IAudioSessionManager = interface(IUnknown)
    ['{BFA971F1-4D5E-40BB-935E-967039BFBEE4}']
    function GetAudioSessionControl(AudioSessionGuid: PGUID; StreamFlags: DWORD; out SessionControl: IAudioSessionControl): HRESULT; stdcall;
    function GetSimpleAudioVolume(AudioSessionGuid: PGUID; StreamFlags: DWORD; out AudioVolume: ISimpleAudioVolume): HRESULT; stdcall;
  end;

  IMMDevice = interface(IUnknown)
    ['{D666063F-1587-4E43-81F1-B948E807363F}']
    function Activate(const iid: TGUID; dwClsCtx: DWORD; pActivationParams: Pointer; out ppInterface): HRESULT; stdcall;
    function OpenPropertyStore(stgmAccess: DWORD; out ppProperties: IInterface): HRESULT; stdcall;
    function GetId(out ppstrId: PWideChar): HRESULT; stdcall;
    function GetState(out pdwState: DWORD): HRESULT; stdcall;
  end;

  IMMDeviceEnumerator = interface(IUnknown)
    ['{A95664D2-9614-4F35-A746-DE8DB63617E6}']
    function EnumAudioEndpoints(dataFlow: Integer; dwStateMask: DWORD; out ppDevices: IInterface): HRESULT; stdcall;
    function GetDefaultAudioEndpoint(dataFlow: Integer; role: Integer; out ppEndpoint: IMMDevice): HRESULT; stdcall;
    function GetDevice(pwstrId: PWideChar; out ppDevice: IMMDevice): HRESULT; stdcall;
    function RegisterEndpointNotificationCallback(pClient: IInterface): HRESULT; stdcall;
    function UnregisterEndpointNotificationCallback(pClient: IInterface): HRESULT; stdcall;
  end;

  // 내부: 콜백 객체가 변경 통지를 컨트롤(TVolumeControlBase)로 되돌려주기 위한 sink
  IVolumeSink = interface
    ['{6E0B9C71-3F2A-4D88-A1C5-9B4E7D0F2A63}']
    function  IsOwnContext(const AContext: TGUID): Boolean;
    procedure NotifyMuteChanged(AMuted: Boolean; AExternal: Boolean);
    procedure NotifyVolumeChanged(APercent: Integer; AExternal: Boolean);
  end;

  // 콜백 공통 기반: 폭주하는 통지를 coalescing 하여 최신 값만 메인 스레드로 디스패치한다.
  // sink 는 [weak] 로 보유해 컨트롤과의 순환 참조(RC 누수)를 방지한다.
  TVolumeCallbackBase = class(TInterfacedObject)
  strict private
    [weak] FSink: IVolumeSink;
    FLock: TCriticalSection;
    FPending: Integer;
    FLatestContext: TGUID;
    FLatestMuted: Boolean;
    FLatestPercent: Integer;
    procedure DispatchLatest;
  strict protected
    // 파생 콜백이 통지를 파싱한 뒤 호출한다(오디오 시스템 스레드에서 호출 가능).
    procedure PushNotification(APercent: Integer; AMuted: Boolean; const AContext: TGUID);
  public
    constructor Create(const ASink: IVolumeSink);
    destructor Destroy; override;
  end;

  // 마스터 볼륨용 콜백
  TEndpointVolumeCallback = class(TVolumeCallbackBase, IAudioEndpointVolumeCallback)
  public
    function OnNotify(pNotify: Pointer): HRESULT; stdcall;
  end;

  // 앱 세션 볼륨용 콜백(IAudioSessionEvents 중 OnSimpleVolumeChanged 만 의미 있게 처리)
  TSessionEventsCallback = class(TVolumeCallbackBase, IAudioSessionEvents)
  public
    function OnDisplayNameChanged(NewDisplayName: PWideChar; EventContext: PGUID): HRESULT; stdcall;
    function OnIconPathChanged(NewIconPath: PWideChar; EventContext: PGUID): HRESULT; stdcall;
    function OnSimpleVolumeChanged(NewVolume: Single; NewMute: BOOL; EventContext: PGUID): HRESULT; stdcall;
    function OnChannelVolumeChanged(ChannelCount: DWORD; NewChannelVolumeArray: PSingle; ChangedChannel: DWORD; EventContext: PGUID): HRESULT; stdcall;
    function OnGroupingParamChanged(NewGroupingParam: PGUID; EventContext: PGUID): HRESULT; stdcall;
    function OnStateChanged(NewState: DWORD): HRESULT; stdcall;
    function OnSessionDisconnected(DisconnectReason: DWORD): HRESULT; stdcall;
  end;

  // 볼륨 컨트롤 공통 기반: debounce·타이머·이벤트·sink 처리를 담당한다.
  // 실제 볼륨 읽기/쓰기와 콜백 등록은 파생 클래스가 가상 메서드로 제공한다.
  TVolumeControlBase = class(TInterfacedObject, IVolumeControl, IVolumeSink)
  strict private
    FHasPendingMute: Boolean;
    FHasPendingVolume: Boolean;
    FNotifyDelayMs: Cardinal;
    FPendingMuteExternal: Boolean;
    FPendingMuted: Boolean;
    FPendingPercent: Integer;
    FPendingVolumeExternal: Boolean;
    FWnd: HWND;

    FOnMuteChanged: TMuteChangeEvent;
    FOnVolumeChanged: TVolumeChangeEvent;
    procedure DoMuteChanged(AMuted: Boolean; AExternal: Boolean);
    procedure DoVolumeChanged(APercent: Integer; AExternal: Boolean);
    procedure FlushPending;
    function  GetMute: Boolean;
    function  GetNotifyDelayMs: Cardinal;
    function  GetOnMuteChanged: TMuteChangeEvent;
    function  GetOnVolumeChanged: TVolumeChangeEvent;
    function  GetVolume: Integer;
    function  IsOwnContext(const AContext: TGUID): Boolean;
    procedure NotifyMuteChanged(AMuted: Boolean; AExternal: Boolean);
    procedure NotifyVolumeChanged(APercent: Integer; AExternal: Boolean);
    procedure RestartTimer;
    procedure SetMute(const AValue: Boolean);
    procedure SetNotifyDelayMs(const AValue: Cardinal);
    procedure SetOnMuteChanged(const AValue: TMuteChangeEvent);
    procedure SetOnVolumeChanged(const AValue: TVolumeChangeEvent);
    procedure SetVolume(const AValue: Integer);
    procedure WndProc(var AMessage: TMessage);
  strict protected
    // 자기 변경 식별용 EventContext. 파생 클래스가 set 시 @FContext 를 넘긴다.
    FContext: TGUID;
    function  DoGetMute: Boolean; virtual; abstract;
    function  DoGetVolumeScalar: Single; virtual; abstract;
    procedure DoRegister; virtual; abstract;
    procedure DoSetMute(AMute: Boolean); virtual; abstract;
    procedure DoSetVolumeScalar(ALevel: Single); virtual; abstract;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Initialize;
  end;

  TMasterVolume = class(TVolumeControlBase)
  strict private
    FCallback: IAudioEndpointVolumeCallback;
    FEndpoint: IAudioEndpointVolume;
  strict protected
    function  DoGetMute: Boolean; override;
    function  DoGetVolumeScalar: Single; override;
    procedure DoRegister; override;
    procedure DoSetMute(AMute: Boolean); override;
    procedure DoSetVolumeScalar(ALevel: Single); override;
  public
    constructor Create;
    destructor Destroy; override;
  end;

  TAppVolume = class(TVolumeControlBase)
  strict private
    FCallback: IAudioSessionEvents;
    FSessionControl: IAudioSessionControl;
    FSimpleVolume: ISimpleAudioVolume;
  strict protected
    function  DoGetMute: Boolean; override;
    function  DoGetVolumeScalar: Single; override;
    procedure DoRegister; override;
    procedure DoSetMute(AMute: Boolean); override;
    procedure DoSetVolumeScalar(ALevel: Single); override;
  public
    constructor Create;
    destructor Destroy; override;
  end;

function GetDefaultDevice: IMMDevice;
var
  LEnumerator: IMMDeviceEnumerator;
begin
  LEnumerator := CreateComObject(CLSID_MMDeviceEnumerator) as IMMDeviceEnumerator;
  OleCheck(LEnumerator.GetDefaultAudioEndpoint(E_RENDER, E_CONSOLE, Result));
end;

{$REGION 'TVolumeCallbackBase'}
constructor TVolumeCallbackBase.Create(const ASink: IVolumeSink);
begin
  inherited Create;

  FSink := ASink;
  FLock := TCriticalSection.Create;
end;

destructor TVolumeCallbackBase.Destroy;
begin
  FLock.Free;

  inherited Destroy;
end;

// 메인 스레드에서 실행. 큐 대기 중 누적된 최신 값 하나만 디스패치한다(coalescing).
procedure TVolumeCallbackBase.DispatchLatest;
var
  LSink: IVolumeSink;
  LPercent: Integer;
  LMuted: Boolean;
  LContext: TGUID;
begin
  // 새 통지가 다시 큐잉될 수 있도록 먼저 pending 을 해제한다.
  TInterlocked.Exchange(FPending, 0);

  FLock.Enter;
  try
    LPercent := FLatestPercent;
    LMuted := FLatestMuted;
    LContext := FLatestContext;
  finally
    FLock.Leave;
  end;

  // [weak] sink: 컨트롤이 이미 해제됐으면 nil
  LSink := FSink;
  if not Assigned(LSink) then
  begin
    Exit;
  end;

  var LExternal := not LSink.IsOwnContext(LContext);
  LSink.NotifyVolumeChanged(LPercent, LExternal);
  LSink.NotifyMuteChanged(LMuted, LExternal);
end;

procedure TVolumeCallbackBase.PushNotification(APercent: Integer; AMuted: Boolean; const AContext: TGUID);
var
  LMe: IInterface;
begin
  // 오디오 시스템 스레드에서 폭주하는 통지의 최신 값만 보관한다.
  FLock.Enter;
  try
    FLatestPercent := APercent;
    FLatestMuted := AMuted;
    FLatestContext := AContext;
  finally
    FLock.Leave;
  end;

  // 이미 대기 중인 통지가 있으면 새로 큐잉하지 않는다(coalescing). backlog 가 쌓이지 않는다.
  if TInterlocked.Exchange(FPending, 1) <> 0 then
  begin
    Exit;
  end;

  // 콜백 객체 자신을 인터페이스로 캡처해 Queue 실행 시점까지 생존을 보장한다.
  LMe := Self;

  TThread.Queue(nil,
    procedure
    begin
      if Assigned(LMe) then
      begin
        DispatchLatest;
      end;
    end);
end;
{$ENDREGION}

{$REGION 'TEndpointVolumeCallback'}
function TEndpointVolumeCallback.OnNotify(pNotify: Pointer): HRESULT;
begin
  Result := S_OK;
  if pNotify = nil then
  begin
    Exit;
  end;

  var LData := PAudioVolumeNotificationData(pNotify);
  PushNotification(Round(LData^.fMasterVolume * 100), LData^.bMuted, LData^.guidEventContext);
end;
{$ENDREGION}

{$REGION 'TSessionEventsCallback'}
function TSessionEventsCallback.OnChannelVolumeChanged(ChannelCount: DWORD; NewChannelVolumeArray: PSingle; ChangedChannel: DWORD; EventContext: PGUID): HRESULT;
begin
  Result := S_OK;
end;

function TSessionEventsCallback.OnDisplayNameChanged(NewDisplayName: PWideChar; EventContext: PGUID): HRESULT;
begin
  Result := S_OK;
end;

function TSessionEventsCallback.OnGroupingParamChanged(NewGroupingParam: PGUID; EventContext: PGUID): HRESULT;
begin
  Result := S_OK;
end;

function TSessionEventsCallback.OnIconPathChanged(NewIconPath: PWideChar; EventContext: PGUID): HRESULT;
begin
  Result := S_OK;
end;

function TSessionEventsCallback.OnSessionDisconnected(DisconnectReason: DWORD): HRESULT;
begin
  Result := S_OK;
end;

function TSessionEventsCallback.OnSimpleVolumeChanged(NewVolume: Single; NewMute: BOOL; EventContext: PGUID): HRESULT;
var
  LContext: TGUID;
begin
  Result := S_OK;

  if Assigned(EventContext) then
  begin
    LContext := EventContext^;
  end
  else
  begin
    LContext := TGUID.Empty;
  end;

  PushNotification(Round(NewVolume * 100), NewMute, LContext);
end;

function TSessionEventsCallback.OnStateChanged(NewState: DWORD): HRESULT;
begin
  Result := S_OK;
end;
{$ENDREGION}

{$REGION 'TVolumeControlBase'}
constructor TVolumeControlBase.Create;
begin
  inherited Create;

  // 자기 변경을 식별하기 위한 고정 EventContext GUID
  FContext := TGUID.NewGuid;

  // debounce 타이머를 수신할 메시지 전용 윈도우(메인 스레드에서 생성)
  FWnd := AllocateHWnd(WndProc);
end;

destructor TVolumeControlBase.Destroy;
begin
  if FWnd <> 0 then
  begin
    KillTimer(FWnd, VOLUME_TIMER_ID);
    DeallocateHWnd(FWnd);
    FWnd := 0;
  end;

  inherited Destroy;
end;

procedure TVolumeControlBase.DoMuteChanged(AMuted: Boolean; AExternal: Boolean);
begin
  if Assigned(FOnMuteChanged) then
  begin
    FOnMuteChanged(Self, AMuted, AExternal);
  end;
end;

procedure TVolumeControlBase.DoVolumeChanged(APercent: Integer; AExternal: Boolean);
begin
  if Assigned(FOnVolumeChanged) then
  begin
    FOnVolumeChanged(Self, APercent, AExternal);
  end;
end;

// debounce 타이머가 만료(변경이 멈춤)됐을 때 누적된 최종값을 한 번만 통지한다.
procedure TVolumeControlBase.FlushPending;
begin
  KillTimer(FWnd, VOLUME_TIMER_ID);

  if FHasPendingVolume then
  begin
    FHasPendingVolume := False;
    DoVolumeChanged(FPendingPercent, FPendingVolumeExternal);
  end;

  if FHasPendingMute then
  begin
    FHasPendingMute := False;
    DoMuteChanged(FPendingMuted, FPendingMuteExternal);
  end;
end;

function TVolumeControlBase.GetMute: Boolean;
begin
  Result := DoGetMute;
end;

function TVolumeControlBase.GetNotifyDelayMs: Cardinal;
begin
  Result := FNotifyDelayMs;
end;

function TVolumeControlBase.GetOnMuteChanged: TMuteChangeEvent;
begin
  Result := FOnMuteChanged;
end;

function TVolumeControlBase.GetOnVolumeChanged: TVolumeChangeEvent;
begin
  Result := FOnVolumeChanged;
end;

function TVolumeControlBase.GetVolume: Integer;
begin
  Result := Round(DoGetVolumeScalar * 100);
end;

procedure TVolumeControlBase.Initialize;
begin
  // Self 를 인터페이스로 캐스팅하므로 반드시 Result(IVolumeControl) 에 대입되어
  // RC >= 1 인 상태(팩토리 함수)에서 호출해야 한다.
  DoRegister;
end;

function TVolumeControlBase.IsOwnContext(const AContext: TGUID): Boolean;
begin
  Result := IsEqualGUID(AContext, FContext);
end;

procedure TVolumeControlBase.NotifyMuteChanged(AMuted: Boolean; AExternal: Boolean);
begin
  // 즉시 모드면 바로 통지
  if FNotifyDelayMs = 0 then
  begin
    DoMuteChanged(AMuted, AExternal);
    Exit;
  end;

  // debounce 모드: 최종값만 보관하고 타이머를 리셋해 변경이 멈출 때까지 통지를 미룬다.
  FPendingMuted := AMuted;
  FPendingMuteExternal := AExternal;
  FHasPendingMute := True;
  RestartTimer;
end;

procedure TVolumeControlBase.NotifyVolumeChanged(APercent: Integer; AExternal: Boolean);
begin
  // 즉시 모드면 바로 통지
  if FNotifyDelayMs = 0 then
  begin
    DoVolumeChanged(APercent, AExternal);
    Exit;
  end;

  // debounce 모드: 최종값만 보관하고 타이머를 리셋해 변경이 멈출 때까지 통지를 미룬다.
  FPendingPercent := APercent;
  FPendingVolumeExternal := AExternal;
  FHasPendingVolume := True;
  RestartTimer;
end;

procedure TVolumeControlBase.RestartTimer;
begin
  // 매 변경마다 타이머를 다시 건다. 마지막 변경 후 FNotifyDelayMs 동안 조용하면 WM_TIMER 가 발생한다.
  KillTimer(FWnd, VOLUME_TIMER_ID);
  SetTimer(FWnd, VOLUME_TIMER_ID, FNotifyDelayMs, nil);
end;

procedure TVolumeControlBase.SetMute(const AValue: Boolean);
begin
  DoSetMute(AValue);
end;

procedure TVolumeControlBase.SetNotifyDelayMs(const AValue: Cardinal);
begin
  FNotifyDelayMs := AValue;
end;

procedure TVolumeControlBase.SetOnMuteChanged(const AValue: TMuteChangeEvent);
begin
  FOnMuteChanged := AValue;
end;

procedure TVolumeControlBase.SetOnVolumeChanged(const AValue: TVolumeChangeEvent);
begin
  FOnVolumeChanged := AValue;
end;

procedure TVolumeControlBase.SetVolume(const AValue: Integer);
begin
  var LValue := AValue;
  if LValue < 0 then
  begin
    LValue := 0;
  end;

  if LValue > 100 then
  begin
    LValue := 100;
  end;

  DoSetVolumeScalar(LValue / 100);
end;

// 메시지 전용 윈도우의 콜백. debounce 타이머 만료(WM_TIMER)만 처리한다.
procedure TVolumeControlBase.WndProc(var AMessage: TMessage);
begin
  if AMessage.Msg = WM_TIMER then
  begin
    FlushPending;
    AMessage.Result := 0;
    Exit;
  end;

  AMessage.Result := DefWindowProc(FWnd, AMessage.Msg, AMessage.WParam, AMessage.LParam);
end;
{$ENDREGION}

{$REGION 'TMasterVolume'}
constructor TMasterVolume.Create;
var
  LDevice: IMMDevice;
begin
  inherited Create;

  LDevice := GetDefaultDevice;
  OleCheck(LDevice.Activate(IID_IAudioEndpointVolume, CLSCTX_ALL, nil, FEndpoint));
end;

destructor TMasterVolume.Destroy;
begin
  if Assigned(FEndpoint) and Assigned(FCallback) then
  begin
    FEndpoint.UnregisterControlChangeNotify(FCallback);
  end;

  FCallback := nil;
  FEndpoint := nil;

  inherited Destroy;
end;

function TMasterVolume.DoGetMute: Boolean;
var
  LMuted: BOOL;
begin
  OleCheck(FEndpoint.GetMute(LMuted));
  Result := LMuted;
end;

function TMasterVolume.DoGetVolumeScalar: Single;
begin
  OleCheck(FEndpoint.GetMasterVolumeLevelScalar(Result));
end;

procedure TMasterVolume.DoRegister;
begin
  FCallback := TEndpointVolumeCallback.Create(Self);
  OleCheck(FEndpoint.RegisterControlChangeNotify(FCallback));
end;

procedure TMasterVolume.DoSetMute(AMute: Boolean);
begin
  OleCheck(FEndpoint.SetMute(AMute, @FContext));
end;

procedure TMasterVolume.DoSetVolumeScalar(ALevel: Single);
begin
  OleCheck(FEndpoint.SetMasterVolumeLevelScalar(ALevel, @FContext));
end;
{$ENDREGION}

{$REGION 'TAppVolume'}
constructor TAppVolume.Create;
var
  LDevice: IMMDevice;
  LManager: IAudioSessionManager;
begin
  inherited Create;

  LDevice := GetDefaultDevice;
  OleCheck(LDevice.Activate(IID_IAudioSessionManager, CLSCTX_ALL, nil, LManager));
  OleCheck(LManager.GetSimpleAudioVolume(nil, 0, FSimpleVolume));
  OleCheck(LManager.GetAudioSessionControl(nil, 0, FSessionControl));
end;

destructor TAppVolume.Destroy;
begin
  if Assigned(FSessionControl) and Assigned(FCallback) then
  begin
    FSessionControl.UnregisterAudioSessionNotification(FCallback);
  end;

  FCallback := nil;
  FSessionControl := nil;
  FSimpleVolume := nil;

  inherited Destroy;
end;

function TAppVolume.DoGetMute: Boolean;
var
  LMuted: BOOL;
begin
  OleCheck(FSimpleVolume.GetMute(LMuted));
  Result := LMuted;
end;

function TAppVolume.DoGetVolumeScalar: Single;
begin
  OleCheck(FSimpleVolume.GetMasterVolume(Result));
end;

procedure TAppVolume.DoRegister;
begin
  FCallback := TSessionEventsCallback.Create(Self);
  OleCheck(FSessionControl.RegisterAudioSessionNotification(FCallback));
end;

procedure TAppVolume.DoSetMute(AMute: Boolean);
begin
  OleCheck(FSimpleVolume.SetMute(AMute, @FContext));
end;

procedure TAppVolume.DoSetVolumeScalar(ALevel: Single);
begin
  OleCheck(FSimpleVolume.SetMasterVolume(ALevel, @FContext));
end;
{$ENDREGION}

function CreateMasterVolume: IVolumeControl;
var
  LVolume: TMasterVolume;
begin
  LVolume := TMasterVolume.Create;
  Result := LVolume;     // RC -> 1: 이후 Initialize 에서 Self 를 인터페이스로 캐스팅해도 안전
  LVolume.Initialize;
end;

function CreateAppVolume: IVolumeControl;
var
  LVolume: TAppVolume;
begin
  LVolume := TAppVolume.Create;
  Result := LVolume;     // RC -> 1
  LVolume.Initialize;
end;

end.
