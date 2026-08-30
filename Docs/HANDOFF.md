# 인계 문서 — 로컬에서 이어받기

이 문서는 원격 세션에서 진행된 Swift 포팅을 **로컬 맥에서 이어받기 위한** 것이다.
먼저 `Docs/PORTING.md`(모듈 대응표·의도적 차이·실측 정확도)와
`Docs/SWIFT_BUILD.md`(빌드 절차)를 함께 읽을 것.

---

## 1. 현재 상태

- 브랜치 `claude/swift-porting-fcp-plugin-bcdrx7`, **PR #1**
  (https://github.com/ssyuk/FaceSlim-swift/pull/1), 7커밋 전부 푸시됨
- `FaceSlimCore` — **Linux에서 294개 테스트 통과.** 포팅의 대부분이 검증된 상태.
  imaging primitive는 실제 OpenCV 4.10 출력(골든 픽스처)과 대조 완료,
  TPS는 scipy `RBFInterpolator`와 일치.
- **Apple 전용 타깃은 한 번도 컴파일된 적이 없다.** 포팅이 Linux에서
  이루어졌고 `#if canImport(...)` 가드 때문에 해당 코드가 통째로 건너뛰어졌다.
  예상되고 문서화된 상태이며, 남은 작업은 대부분 여기에 있다.

---

## 2. 지금 막힌 지점 — 1차 컴파일 에러 3건 (미수정)

`Sources/FaceSlimAppleKit/CoreGraphicsBridge.swift` 의 `:104`, `:167`, `:168`

```
Type 'NSAttributedString.Key' has no member 'font'            (x2)
Type 'NSAttributedString.Key' has no member 'foregroundColor'
```

**원인.** `.font` / `.foregroundColor`는 **AppKit(macOS)·UIKit(iOS)에서 선언**된다.
Foundation에도 CoreText에도 없다. 이 파일은 `Foundation` / `CoreGraphics` /
`CoreText`만 import한다.

**수정 방침 — AppKit을 import하지 않는다.**
`import AppKit`으로도 에러는 사라지지만, FxPlug 플러그인은 XPC로
out-of-process 실행되며 AppKit을 링크할 이유가 없다. CoreText 자신의 속성 키를
쓰는 것이 옳다. `NSAttributedString.Key`는 String을 감싸는 RawRepresentable이고
CoreText가 이 키를 그대로 읽는다.

`import CoreText` 아래, 클래스 선언 앞에 추가:

```swift
// CoreText's own attribute keys. NSAttributedString.Key.font and
// .foregroundColor are declared in AppKit/UIKit, not Foundation, so using them
// would drag AppKit into a plug-in that has no business linking it.
private enum CTAttribute {
    static let font = NSAttributedString.Key(kCTFontAttributeName as String)
    static let foregroundColor = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
}
```

그리고 세 곳을 치환:

| 위치 | 변경 |
|---|---|
| `:104` | `.font:` → `CTAttribute.font:` |
| `:167` | `.font:` → `CTAttribute.font:` |
| `:168` | `.foregroundColor:` → `CTAttribute.foregroundColor:` |

---

## 3. 이어서 나올 것으로 예상되는 에러

전부 **플랫폼 API 표면 불일치이지 로직 문제가 아니다.** 대부분 fix-it으로 해결된다.

| 파일 | 예상 원인 |
|---|---|
| `AVFoundationMedia.swift` | `AVAsset.tracks(withMediaType:)`, `.duration`이 최신 SDK에서 deprecated, async 버전 요구 가능성 높음 |
| `ImageIOCodec.swift` | ImageIO 프로퍼티 키 이름·타입 |
| `VisionOpticalFlow.swift` | `VNGenerateOpticalFlowRequest` API 형태 |
| `TPSMetalEngine.swift` | Metal 버퍼·파이프라인 타입 |

---

## 4. ⚠️ 조용히 실패하는 이슈 — 반드시 확인할 것

`Package.swift`가 Metal 셰이더를 `.process("Shaders")` **리소스**로 선언한다.
Linux 빌드가 `.metal`을 "미처리 파일"로 경고하는 것을 막으려던 조치인데,
Apple 플랫폼에서는 이 선언 때문에 셰이더가 **metallib으로 컴파일되지 않고
그대로 복사될** 수 있다.

그러면 `makeDefaultLibrary(bundle:)`가 nil을 반환하고
`TPSMetalEngine.init?`이 실패한다. 그런데 설계상 실패 시 CPU 경로로 폴백하므로
**크래시도 경고도 없이 GPU 경로만 조용히 죽는다.** 눈치채기 어렵다.

- **확인:** macOS에서 `TPSMetalEngine(bundle:)`이 nil인지 검사
- **nil이면:** `Package.swift`의 `FaceSlimMetal` 타깃에서 `resources:` 선언을
  제거 → SwiftPM이 `.metal`을 소스로 인식해 컴파일하게 한다

---

## 5. Xcode 실무 메모

```bash
xed .    # 리포 루트에서 — Package.swift를 Xcode가 인식해 연다
```

- **테스트는 패키지 스킴 `FaceSlim`** → ⌘U.
  `FaceSlimCore`는 라이브러리 제품 스킴이라 테스트 타깃이 없고 ⌘U가 회색이다.
- **첫 컴파일은 스킴 `FaceSlimAppleKit`** → ⌘B. 여기서 위 에러들이 나온다.
- 추론 의존성(ONNX Runtime, MediaPipe)을 붙이면 `#if canImport` 가드가 풀리며
  **어댑터 코드도 그때 처음 컴파일된다.** 수정 한 라운드를 더 예상할 것.
  붙이는 방법은 `Plugin/FaceSlimFX/README.md` 참조.

---

## 6. 하지 말 것

- **새 PR을 만들지 말 것.** 이 브랜치에 푸시하면 PR #1이 갱신된다.
- **코어 로직을 수정하지 말 것.** 남은 작업은 API 표면 정정이며,
  `swift test`의 294개는 그대로 통과해야 한다. 깨진다면 수정이 과했다는 신호다.
- **의도적 차이를 "버그"로 되돌리지 말 것.** `Docs/PORTING.md`에 9가지가
  근거와 함께 적혀 있다 (예: 치아 미백은 원본 Python이 `NameError`로 동작하지
  않던 것을 고친 것이다).

---

## 7. 검증

```bash
swift build --target FaceSlimAppleKit   # 1차 목표: 에러 0
swift build -c release                  # AppleKit + Metal 전체
swift test                              # 294개 유지 — 회귀 없음 확인
```
