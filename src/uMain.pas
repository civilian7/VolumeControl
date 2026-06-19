unit uMain;

interface

{$REGION 'uses'}
uses
  Winapi.Windows,
  Winapi.Messages,
  System.SysUtils,
  System.Variants,
  System.Classes,
  Vcl.Graphics,
  Vcl.Controls,
  Vcl.Forms,
  Vcl.Dialogs,
  Vcl.ComCtrls,
  Vcl.StdCtrls,
  Vcl.ExtCtrls,
  Audio.Volume;
{$ENDREGION}

type
  TfrmMain = class(TForm)
    gbMaster: TGroupBox;
    lblMaster: TLabel;
    tbMaster: TTrackBar;
    chkMasterMute: TCheckBox;
    gbApp: TGroupBox;
    lblApp: TLabel;
    tbApp: TTrackBar;
    chkAppMute: TCheckBox;
    procedure FormCreate(Sender: TObject);
    procedure tbMasterChange(Sender: TObject);
    procedure tbAppChange(Sender: TObject);
    procedure chkMasterMuteClick(Sender: TObject);
    procedure chkAppMuteClick(Sender: TObject);
  strict private
    FApp: IVolumeControl;
    FMaster: IVolumeControl;
    FUpdatingApp: Boolean;
    FUpdatingMaster: Boolean;
    procedure HandleAppMuteChanged(Sender: TObject; AMuted: Boolean; AExternal: Boolean);
    procedure HandleAppVolumeChanged(Sender: TObject; APercent: Integer; AExternal: Boolean);
    procedure HandleMasterMuteChanged(Sender: TObject; AMuted: Boolean; AExternal: Boolean);
    procedure HandleMasterVolumeChanged(Sender: TObject; APercent: Integer; AExternal: Boolean);
    procedure UpdateAppLabel(APercent: Integer);
    procedure UpdateMasterLabel(APercent: Integer);
  end;

var
  frmMain: TfrmMain;

implementation

{$R *.dfm}

const
  // 변경 통지 debounce 유휴 시간(밀리초). 0 이면 즉시 반영(coalescing 이 backlog 를 막아 부드럽게 실시간 추종).
  // 외부 변경에 최종값만 반영하고 싶으면 200 등으로 올린다.
  NOTIFY_DELAY_MS = 0;

procedure TfrmMain.chkAppMuteClick(Sender: TObject);
begin
  if FUpdatingApp then
  begin
    Exit;
  end;

  FApp.Mute := chkAppMute.Checked;
end;

procedure TfrmMain.chkMasterMuteClick(Sender: TObject);
begin
  if FUpdatingMaster then
  begin
    Exit;
  end;

  FMaster.Mute := chkMasterMute.Checked;
end;

procedure TfrmMain.FormCreate(Sender: TObject);
begin
  gbMaster.Caption := '전체 볼륨';
  gbApp.Caption := '이 앱 볼륨';
  chkMasterMute.Caption := '음소거';
  chkAppMute.Caption := '음소거';

  FMaster := CreateMasterVolume;
  FMaster.NotifyDelayMs := NOTIFY_DELAY_MS;
  FMaster.OnVolumeChanged := HandleMasterVolumeChanged;
  FMaster.OnMuteChanged := HandleMasterMuteChanged;

  FApp := CreateAppVolume;
  FApp.NotifyDelayMs := NOTIFY_DELAY_MS;
  FApp.OnVolumeChanged := HandleAppVolumeChanged;
  FApp.OnMuteChanged := HandleAppMuteChanged;

  // 초기 상태 반영. Position/Checked 대입이 OnChange/OnClick 을 유발하므로 가드한다.
  FUpdatingMaster := True;
  try
    tbMaster.Position := FMaster.Volume;
    chkMasterMute.Checked := FMaster.Mute;
  finally
    FUpdatingMaster := False;
  end;

  FUpdatingApp := True;
  try
    tbApp.Position := FApp.Volume;
    chkAppMute.Checked := FApp.Mute;
  finally
    FUpdatingApp := False;
  end;

  UpdateMasterLabel(FMaster.Volume);
  UpdateAppLabel(FApp.Volume);
end;

procedure TfrmMain.HandleAppMuteChanged(Sender: TObject; AMuted: Boolean; AExternal: Boolean);
begin
  if not AExternal then
  begin
    Exit;
  end;

  FUpdatingApp := True;
  try
    chkAppMute.Checked := AMuted;
  finally
    FUpdatingApp := False;
  end;
end;

procedure TfrmMain.HandleAppVolumeChanged(Sender: TObject; APercent: Integer; AExternal: Boolean);
begin
  // 앱 자신이 바꾼 변경은 무시하고 외부 변경만 트랙바에 반영한다.
  if not AExternal then
  begin
    Exit;
  end;

  FUpdatingApp := True;
  try
    tbApp.Position := APercent;
  finally
    FUpdatingApp := False;
  end;

  UpdateAppLabel(APercent);
end;

procedure TfrmMain.HandleMasterMuteChanged(Sender: TObject; AMuted: Boolean; AExternal: Boolean);
begin
  if not AExternal then
  begin
    Exit;
  end;

  FUpdatingMaster := True;
  try
    chkMasterMute.Checked := AMuted;
  finally
    FUpdatingMaster := False;
  end;
end;

procedure TfrmMain.HandleMasterVolumeChanged(Sender: TObject; APercent: Integer; AExternal: Boolean);
begin
  // 앱 자신이 바꾼 변경은 무시하고 외부 변경만 트랙바에 반영한다.
  if not AExternal then
  begin
    Exit;
  end;

  FUpdatingMaster := True;
  try
    tbMaster.Position := APercent;
  finally
    FUpdatingMaster := False;
  end;

  UpdateMasterLabel(APercent);
end;

procedure TfrmMain.tbAppChange(Sender: TObject);
begin
  if FUpdatingApp then
  begin
    Exit;
  end;

  FApp.Volume := tbApp.Position;
  UpdateAppLabel(tbApp.Position);
end;

procedure TfrmMain.tbMasterChange(Sender: TObject);
begin
  if FUpdatingMaster then
  begin
    Exit;
  end;

  FMaster.Volume := tbMaster.Position;
  UpdateMasterLabel(tbMaster.Position);
end;

procedure TfrmMain.UpdateAppLabel(APercent: Integer);
begin
  lblApp.Caption := Format('이 앱 볼륨: %d%%', [APercent]);
end;

procedure TfrmMain.UpdateMasterLabel(APercent: Integer);
begin
  lblMaster.Caption := Format('전체 볼륨: %d%%', [APercent]);
end;

end.
