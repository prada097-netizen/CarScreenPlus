# CarScreen+ — 와이드 화면용 CarPlay 전체 화면 트윅

**[English below](#english)**

CarPlay 화면에 아무 앱이나 **전체 화면**으로 띄우는 탈옥 트윅입니다. 현대·기아·제네시스처럼 와이드 화면을 쓰는 차에서도 좌우 빈 공간 없이 꽉 채우도록 만들었습니다. (현재 기아 EV9에서 확인)

Run any app **full screen** on your car's CarPlay display — sized for wide screens in Hyundai, Kia and Genesis cars (tested on the Kia EV9).

> ⚠️ **운전 중에는 절대 영상을 보지 마세요. 주차 중에만 사용하세요.**
> 대한민국 도로교통법은 운전 중 영상 시청을 금지합니다.
> **Never watch video while driving. Use only while parked.**

## 기능
- CarPlay 화면에서 유튜브, 크롬 등 일반 앱 실행 (설정 → CarScreen+ → 지금 CarPlay로 실행)
- 와이드 화면 맞춤: 늘리기 / 채우기(비율 유지) / 영상 꽉 채우기(16:9 영상 좌우 끝까지)
- 전체 화면 버튼 자동 숨김 (화면을 한 번 누르면 다시 표시, 두 번 누르면 전체 화면 해제)
- 가로/세로 회전 대응, 진단 로그 복사
- 설정 화면 한국어·영어 지원 (아이폰 언어에 따라 자동 전환)

## 설치
Sileo에 저장소 추가: `https://prada097-netizen.github.io/CarScreenPlus/`

- 대상: iOS 15–17 rootless 탈옥 (Dopamine 등), arm64e
- **RootHide** 사용자도 같은 저장소에서 바로 설치할 수 있습니다 (RootHide용 패키지 포함, 변환 필요 없음).
- 확인된 환경: iPhone 15 Pro / iOS 17.0.3 / Dopamine RootHide / Kia EV9. 다른 환경은 제보 부탁드립니다.

## 알려진 제한
- 넷플릭스·디즈니+ 등 DRM 앱은 영상이 검게 나올 수 있습니다 (iOS 보호 기능).
- 세로 전용 화면(예: 유튜브 홈)은 처음에 세로로 뜬 뒤 잠시 후 가로로 바뀝니다.

## 문제 제보
설정 → CarScreen+ → 진단 로그 복사 후 [Issues](https://github.com/prada097-netizen/CarScreenPlus/issues)에 붙여 주세요.

## 후원
무료입니다. 도움이 되셨다면 후원해 주세요.
- 해외 / Worldwide: [Ko-fi](https://ko-fi.com/carscreenplus)
- 국내: [카카오페이](https://qr.kakaopay.com/FFQbLAnIy)

## 빌드
Theos (rootless) + Apple clang 13 툴체인. iOS 17의 arm64e 서명 검사 때문에 정적 Objective-C 클래스를 쓰지 않고 런타임에 클래스를 만들며, `tools/fix_arm64e.py`로 arm64e 헤더를 보정합니다. RootHide용 패키지는 `tools/roothide_convert.sh`로 만듭니다.
```
make package FINALPACKAGE=1
```

## 라이선스
Apache License 2.0. [CarPlayEnable (carplay-cast)](https://github.com/EthanArbuckle/carplay-cast) by Ethan Arbuckle을 수정한 버전입니다. 자세한 내용은 [LICENSE](LICENSE)와 [NOTICE](NOTICE)를 보세요.

---

## English

**CarScreen+** is a free jailbreak tweak that runs any app **full screen** on your car's CarPlay display. It is made for wide screens, such as those in Hyundai, Kia and Genesis cars, so apps fill the whole screen with no empty bars on the sides. (Tested on the Kia EV9.)

> ⚠️ **Never watch video while driving. Use only while parked.**

### Features
- Run regular apps such as YouTube and Chrome on the CarPlay screen (Settings → CarScreen+ → Launch on CarPlay Now)
- Wide-screen fit modes: Stretch / Fill (keeps aspect ratio) / Video fill (16:9 video edge to edge)
- Auto-hiding fullscreen button (tap once to show it, double-tap to leave fullscreen)
- Portrait/landscape rotation handling, diagnostic log copy
- Settings screen in English and Korean (follows your iPhone language)

### Install
Add this repo in Sileo: `https://prada097-netizen.github.io/CarScreenPlus/`

- Requires: iOS 15–17 rootless jailbreak (e.g. Dopamine), arm64e
- **RootHide** users can install straight from the same repo too (a RootHide build is included, no conversion needed).
- Tested: iPhone 15 Pro / iOS 17.0.3 / Dopamine RootHide / Kia EV9. Reports from other setups are welcome.

### Known limitations
- DRM apps such as Netflix and Disney+ may show a black video (iOS protection).
- Portrait-only screens (e.g. the YouTube home screen) open in portrait and switch to landscape after a moment.

### Reporting problems
Settings → CarScreen+ → Copy Diagnostic Log, then paste it into [Issues](https://github.com/prada097-netizen/CarScreenPlus/issues).

### Support
CarScreen+ is free. If it helps you, you can support it on [Ko-fi](https://ko-fi.com/carscreenplus).

### License
Apache License 2.0. A modified version of [CarPlayEnable (carplay-cast)](https://github.com/EthanArbuckle/carplay-cast) by Ethan Arbuckle. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
