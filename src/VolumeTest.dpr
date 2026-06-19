program VolumeTest;

uses
  Winapi.ActiveX,
  Vcl.Forms,
  uMain in 'uMain.pas' {frmMain},
  Audio.Volume in 'Audio.Volume.pas';

{$R *.res}

begin
  // COM 아파트먼트(STA) 초기화. IAudioSessionEvents 등 통지 콜백의 COM 마샬링에 필수.
  // 이 호출이 없으면 앱 세션 볼륨 통지 등록 시 마샬링이 미정의 상태가 되어 AV/비정상 종료가 발생한다.
  CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  try
    Application.Initialize;
    Application.MainFormOnTaskbar := True;
    Application.CreateForm(TfrmMain, frmMain);
    Application.Run;
  finally
    CoUninitialize;
  end;
end.
