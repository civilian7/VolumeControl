program VolumeSmoke;

// 콘솔 스모크 테스트: 마스터/앱 볼륨 제어 + 외부 변경 통지의 AV/예외 여부를 실제 실행으로 검증한다.
// - 각 볼륨에 대해 Create → SetVolume(제어) → TThread.Queue 통지 수신 → 원복 → 해제 경로를 점검
// - 볼륨을 바꿨다가 원복하므로 시스템 볼륨에 영구 영향은 없다.

{$APPTYPE CONSOLE}
{$STRONGLINKTYPES ON}

{$REGION 'uses'}
uses
  System.SysUtils,
  System.Classes,
  Winapi.ActiveX,
  Audio.Volume;
{$ENDREGION}

type
  TProbe = class
  strict private
    FName: string;
    FVolumeCount: Integer;
  public
    constructor Create(const AName: string);
    procedure OnVolume(Sender: TObject; APercent: Integer; AExternal: Boolean);
    property VolumeCount: Integer read FVolumeCount;
  end;

constructor TProbe.Create(const AName: string);
begin
  inherited Create;

  FName := AName;
end;

procedure TProbe.OnVolume(Sender: TObject; APercent: Integer; AExternal: Boolean);
begin
  Inc(FVolumeCount);
  WriteLn(Format('  [%s 통지] OnVolumeChanged: %d%% (AExternal=%s)', [FName, APercent, BoolToStr(AExternal, True)]));
end;

// TThread.Queue 로 메인 스레드에 위임된 통지를 처리하기 위해 일정 시간 동안 동기화 큐를 비운다.
procedure PumpQueue(AMilliseconds: Cardinal);
begin
  var LElapsed: Cardinal := 0;
  while LElapsed < AMilliseconds do
  begin
    CheckSynchronize(50);
    Inc(LElapsed, 50);
  end;
end;

procedure ExerciseVolume(const ACaption: string; const AVolume: IVolumeControl);
var
  LProbe: TProbe;
begin
  LProbe := TProbe.Create(ACaption);
  try
    AVolume.OnVolumeChanged := LProbe.OnVolume;

    var LOriginal := AVolume.Volume;
    WriteLn(Format('[%s] 현재 볼륨: %d%%', [ACaption, LOriginal]));

    var LTarget := 30;
    if LOriginal = LTarget then
    begin
      LTarget := 50;
    end;

    WriteLn(Format('[%s] 제어: SetVolume(%d)', [ACaption, LTarget]));
    AVolume.Volume := LTarget;
    PumpQueue(600);

    WriteLn(Format('[%s] 읽기 검증: %d%% (기대 %d%%), 통지 수신 %d 회', [ACaption, AVolume.Volume, LTarget, LProbe.VolumeCount]));

    WriteLn(Format('[%s] 원복: SetVolume(%d)', [ACaption, LOriginal]));
    AVolume.Volume := LOriginal;
    PumpQueue(400);
  finally
    LProbe.Free;
  end;
end;

procedure RunSmoke;
var
  LMaster: IVolumeControl;
  LApp: IVolumeControl;
begin
  LMaster := CreateMasterVolume;
  LApp := CreateAppVolume;

  ExerciseVolume('마스터', LMaster);
  WriteLn;
  ExerciseVolume('앱', LApp);
  WriteLn;

  WriteLn('해제: 인터페이스 nil 대입 → Destroy/Unregister');
  LApp := nil;
  LMaster := nil;
  PumpQueue(300);   // 해제 후 잔존 통지가 있어도 [weak] 가드로 안전해야 함

  WriteLn('=> 제어/통지/해제 경로 완료, AV·예외 없음');
end;

begin
  CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  try
    try
      RunSmoke;
      WriteLn;
      WriteLn('RESULT: OK');
    except
      on E: Exception do
      begin
        WriteLn(Format('RESULT: FAIL - %s: %s', [E.ClassName, E.Message]));
        ExitCode := 1;
      end;
    end;
  finally
    CoUninitialize;
  end;
end.
