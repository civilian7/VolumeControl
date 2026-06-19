object frmMain: TfrmMain
  Left = 207
  Top = 390
  Caption = 'Simple Volume Control'
  ClientHeight = 244
  ClientWidth = 288
  Color = clBtnFace
  Font.Charset = DEFAULT_CHARSET
  Font.Color = clWindowText
  Font.Height = -12
  Font.Name = 'Segoe UI'
  Font.Style = []
  Position = poDesigned
  OnCreate = FormCreate
  TextHeight = 15
  object gbMaster: TGroupBox
    Left = 8
    Top = 8
    Width = 272
    Height = 108
    Caption = 'gbMaster'
    TabOrder = 0
    object lblMaster: TLabel
      Left = 16
      Top = 24
      Width = 100
      Height = 15
      Caption = 'lblMaster'
    end
    object tbMaster: TTrackBar
      Left = 12
      Top = 44
      Width = 248
      Height = 33
      Max = 100
      Frequency = 5
      TabOrder = 0
      OnChange = tbMasterChange
    end
    object chkMasterMute: TCheckBox
      Left = 16
      Top = 80
      Width = 97
      Height = 17
      Caption = 'chkMasterMute'
      TabOrder = 1
      OnClick = chkMasterMuteClick
    end
  end
  object gbApp: TGroupBox
    Left = 8
    Top = 124
    Width = 272
    Height = 108
    Caption = 'gbApp'
    TabOrder = 1
    object lblApp: TLabel
      Left = 16
      Top = 24
      Width = 100
      Height = 15
      Caption = 'lblApp'
    end
    object tbApp: TTrackBar
      Left = 12
      Top = 44
      Width = 248
      Height = 33
      Max = 100
      Frequency = 5
      TabOrder = 0
      OnChange = tbAppChange
    end
    object chkAppMute: TCheckBox
      Left = 16
      Top = 80
      Width = 97
      Height = 17
      Caption = 'chkAppMute'
      TabOrder = 1
      OnClick = chkAppMuteClick
    end
  end
end
