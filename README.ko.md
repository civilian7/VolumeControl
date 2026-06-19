# VolumeControl

**Core Audio(WASAPI)** API로 Windows 볼륨을 제어하고 **외부 볼륨 변경에 반응**하는 Delphi(VCL) 샘플입니다. Windows 볼륨 믹서·볼륨키·다른 앱에서 볼륨을 바꾸면 트랙바가 실시간으로 따라 움직입니다.

[English](README.md) | 한국어

![스크린샷](docs/screenshot.png)

## 기능

- **하나의 인터페이스로 두 가지 볼륨 제어** (`IVolumeControl`)
  - **전체(마스터) 볼륨** — 기본 출력 장치의 전체 볼륨 (`IAudioEndpointVolume`)
  - **앱 볼륨** — 현재 프로세스의 오디오 세션 볼륨. Windows 볼륨 믹서에 앱별로 뜨는 그 슬라이더 (`ISimpleAudioVolume`)
- **외부 변경 통지 수신** — `IAudioEndpointVolumeCallback` / `IAudioSessionEvents`를 등록해, 시스템 어디서든 일어난 볼륨/뮤트 변경을 UI에 반영합니다.
- **자기 변경 vs 외부 변경 구분** — 모든 `Set` 호출 시 고정 *EventContext GUID*를 넘기고, 콜백에서 이를 비교해 본 앱이 바꾼 것(`AExternal = False`)인지 외부에서 바꾼 것(`AExternal = True`)인지 판별합니다.
- **스레드 안전한 UI 갱신** — 콜백은 오디오 시스템 워커 스레드에서 호출되며, `TThread.Queue`로 메인 스레드에 위임해 처리합니다.
- **통지 병합(coalescing)** — 통지가 폭주할 때(예: 믹서 슬라이더 드래그) 최신 값만 디스패치하므로 backlog가 쌓이지 않고 트랙바가 부드럽게 따라옵니다.
- **선택적 debounce** — `IVolumeControl.NotifyDelayMs`. `0`이면 즉시 반영, 0보다 크면 변경이 멈춘 뒤 최종값만 한 번 통지합니다.

## 외부 변경 통지 동작 방식

Windows Core Audio는 "드래그가 끝났다"는 신호를 주지 않고, **값이 바뀔 때마다** 통지를 보냅니다. 이 샘플은 다음과 같이 처리합니다:

1. `OnNotify` / `OnSimpleVolumeChanged`가 Core Audio 워커 스레드에서 호출됩니다.
2. 최신 값을 락으로 보관하고 `TThread.Queue`로 작업 1개만 큐잉합니다(coalescing).
3. 메인 스레드에서 `OnVolumeChanged` / `OnMuteChanged` 이벤트로 디스패치합니다.
4. 폼이 해당 트랙바를 갱신하되, 프로그램적 `Position` 변경이 다시 `SetVolume`을 호출하지 않도록 플래그로 가드합니다.

## 프로젝트 구조

| 파일 | 용도 |
|------|------|
| `src/Audio.Volume.pas` | 볼륨 제어 + 통지 라이브러리. `IVolumeControl`, `CreateMasterVolume`, `CreateAppVolume` 및 공통 기반 클래스(`TVolumeControlBase`, `TVolumeCallbackBase`). |
| `src/uMain.pas` / `.dfm` | 메인 VCL 폼. 두 볼륨 그룹(전체/앱), 각각 트랙바·실시간 퍼센트 라벨·음소거 체크박스. |
| `src/VolumeTest.dpr` | GUI 애플리케이션. COM(STA)을 초기화하고 폼을 실행합니다. |
| `src/VolumeSmoke.dpr` | GUI 없이 제어/통지/해제 경로를 점검하는 콘솔 스모크 테스트. |

## 요구 사항

- **Delphi 13**(Embarcadero Studio 37.0) 또는 호환 버전
- **Windows Vista 이상**(Core Audio / WASAPI)
- 타깃 플랫폼: **Win64**

> **COM 초기화가 필수입니다.** GUI 프로그램은 `VolumeTest.dpr`에서 `CoInitializeEx(nil, COINIT_APARTMENTTHREADED)`를 호출합니다. 이 호출이 없으면 오디오 세션 통지 등록 시 COM 마샬링이 미정의 상태가 되어, 앱 볼륨 첫 변경에서 비정상 종료할 수 있습니다.

## 빌드

IDE 사용: `src/VolumeTest.dproj`를 열고 빌드합니다(실행파일은 `BIN`에 생성).

커맨드라인 컴파일러 사용:

```sh
"C:/Program Files (x86)/Embarcadero/Studio/37.0/bin/dcc64.exe" src/VolumeTest.dpr -B -E"BIN"
```

콘솔 스모크 테스트 실행:

```sh
"C:/Program Files (x86)/Embarcadero/Studio/37.0/bin/dcc64.exe" src/VolumeSmoke.dpr -B
```

## 사용 예

```pascal
var LVolume: IVolumeControl := CreateMasterVolume;   // 또는 CreateAppVolume
LVolume.NotifyDelayMs := 0;                          // 0 = 즉시, > 0 = debounce(밀리초)
LVolume.OnVolumeChanged :=
  procedure(Sender: TObject; APercent: Integer; AExternal: Boolean)
  // ... 핸들러 ...
LVolume.Volume := 50;                                // 50% 로 설정
```

## 라이선스

MIT
