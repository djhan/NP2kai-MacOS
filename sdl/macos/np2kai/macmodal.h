/**
 * @file	macmodal.h
 * @brief	Cocoa 모달 대화상자 공통 라이프사이클 · UI 헬퍼 및 네이티브 알림/정보 패널 인터페이스
 */

#pragma once

/// 내장 `menubase` 제외 환경에서 사용하는 대화상자 응답 ID (`embed/menubase/menubase.h`와 호환).
enum {
	DID_STATIC			= 0,
	DID_OK,
	DID_CANCEL,
	DID_ABORT,
	DID_RETRY,
	DID_IGNORE,
	DID_YES,
	DID_NO,
	DID_APPLY,
	DID_USER
};

/// `macdlg_mbox()` 버튼 및 아이콘 조합 플래그 (`embed/menubase/menumbox.h`와 호환).
enum {
	MBOX_OK				= 0x0000,
	MBOX_OKCANCEL		= 0x0001,
	MBOX_ABORT			= 0x0002,
	MBOX_YESNOCAN		= 0x0003,
	MBOX_YESNO			= 0x0004,
	MBOX_RETRY			= 0x0005,
	MBOX_ICONSTOP		= 0x0010,
	MBOX_ICONQUESTION	= 0x0020,
	MBOX_ICONEXCLAME	= 0x0030,
	MBOX_ICONINFO		= 0x0040
};

#ifdef __cplusplus
extern "C" {
#endif

/// Cocoa 모달 대화상자 진입 전 마우스·키보드·게임패드·사운드를 안전하게 정지한다.
///
/// - Returns: 모달 진입에 성공하면 `TRUE`, 이미 모달이 활성 상태이면 `FALSE`.
BOOL macmodal_enter(void);

/// Cocoa 모달 대화상자 종료 후 에뮬레이터 상태와 타이밍을 복원한다.
///
/// - Parameters:
///   - shouldRedrawScreen: 종료 직후 PC-98 화면을 다시 그릴지 여부.
void macmodal_leave(BOOL shouldRedrawScreen);

/// 현재 Cocoa 모달 대화상자가 활성 상태인지 반환한다.
///
/// - Returns: 모달이 열려 있으면 `TRUE`, 아니면 `FALSE`.
BOOL macmodal_isactive(void);

/// macOS 네이티브 `NSAlert` 메시지 박스를 표시하고 사용자 응답 ID를 반환한다.
///
/// - Parameters:
///   - message: 본문 메시지 문자열.
///   - title: 제목 문자열.
///   - type: `MBOX_*` 버튼 및 아이콘 조합 플래그.
/// - Returns: 선택된 버튼에 대응하는 `DID_*` 값. 실패 시 `0`.
int macdlg_mbox(const OEMCHAR *message, const OEMCHAR *title, UINT type);

/// macOS 표준 About 패널을 표시한다.
void macdlg_about(void);

#ifdef __cplusplus
}
#endif

#if defined(__OBJC__)

/// 에뮬레이터 메인 창(`NSWindow`)을 반환한다.
///
/// - Returns: 메인 `NSWindow` 인스턴스. 조회 실패 시 `[NSApp mainWindow]`.
NSWindow *macmodal_main_window(void);

/// 전체 화면 Space 위에서도 정상 표시되는 모달용 `NSPanel`을 생성한다.
///
/// - Parameters:
///   - title: 패널 제목.
///   - contentSize: 콘텐츠 영역 크기(pt).
/// - Returns: 설정이 적용된 `NSPanel` 인스턴스.
NSPanel *macmodal_create_panel(NSString *title, NSSize contentSize);

/// 지정한 `NSPanel`을 화면 중앙에 배치하고 모달 루프로 실행한다.
///
/// - Parameters:
///   - panel: 실행할 모달 패널.
/// - Returns: `[NSApp runModalForWindow:]` 종료 코드 (`NSModalResponseOK` / `NSModalResponseCancel`).
NSInteger macmodal_run_panel(NSPanel *panel);

/// 지정한 시간 후 자동으로 닫히는 정보성 `NSAlert`를 모달로 표시한다.
///
/// - Parameters:
///   - messageText: 알림 주 제목 문자열. `nil`이면 기본 앱 이름을 사용한다.
///   - informativeText: 보조 안내 문자열. `nil`이면 빈 문자열을 사용한다.
///   - timeoutSeconds: 자동 닫힘 대기 시간(초). `0` 이하이면 자동 닫힘 타이머를 설정하지 않는다.
///
/// # 예제
/// ```objc
/// macmodal_show_timed_alert(
///     NSLocalizedString(@"alert.reset_required.message", @""),
///     @"",
///     5.0);
/// ```
void macmodal_show_timed_alert(NSString *messageText,
							   NSString *informativeText,
							   NSTimeInterval timeoutSeconds);

/// 체크박스 버튼(`NSButtonTypeSwitch`)을 생성한다.
NSButton *macmodal_create_checkbox(NSString *title, BOOL isChecked, id target, SEL action);

/// 동일한 타깃과 액션을 공유하는 라디오 버튼 배열(`NSButtonTypeRadio`)을 생성한다.
NSArray<NSButton *> *macmodal_create_radios(NSArray<NSString *> *titles,
											 NSInteger selectedIndex,
											 id target,
											 SEL action);

/// 연속 슬라이더(`NSSlider`)를 생성한다.
NSSlider *macmodal_create_slider(double minValue,
								 double maxValue,
								 double currentValue,
								 id target,
								 SEL action);

/// 읽기 전용 텍스트 라벨(`NSTextField`)을 생성한다.
NSTextField *macmodal_create_label(NSString *text, NSTextAlignment alignment, NSFont *font);

/// 우측 정렬된 `Cancel` / `OK` 표준 버튼 행(`NSStackView`)을 생성한다.
NSStackView *macmodal_create_ok_cancel_row(id target, SEL okAction, SEL cancelAction);

/// 볼드 시스템 폰트가 적용된 섹션 제목 라벨(`NSTextField`)을 생성한다.
NSTextField *macmodal_create_section_header(NSString *title);

/// 가로 구분선(`NSBoxSeparator`)을 생성한다.
NSBox *macmodal_create_separator(void);

/// 여러 컨트롤을 수직 가운데 정렬된 가로 `NSStackView`로 묶는다.
NSStackView *macmodal_create_hstack(NSArray<NSView *> *views, CGFloat spacing);

/// 좌측 라벨(우정렬) · 우측 컨트롤(좌정렬) 구조의 2열 `NSGridView` 폼을 생성한다.
NSGridView *macmodal_create_form_grid(void);

/// 2열 `NSGridView`에 병합된 섹션 헤더 행을 추가한다.
void macmodal_grid_add_section_header(NSGridView *gridView, NSString *title);

/// 2열 `NSGridView`에 가로 구분선(`NSBoxSeparator`) 행을 추가한다.
void macmodal_grid_add_separator(NSGridView *gridView);

/// 탭 콘텐츠 뷰에 여백과 상단 고정 Auto Layout 제약을 부여한 래퍼 뷰를 생성한다.
NSView *macmodal_wrap_tab_content(NSView *contentView, NSEdgeInsets insets);

/// 선택된 탭 콘텐츠의 자연 높이에 맞춰 패널 높이를 상단 고정으로 조절한다.
void macmodal_resize_panel_for_tab(NSPanel *panel,
								   NSTabView *tabView,
								   NSLayoutConstraint *tabHeightConstraint,
								   NSView *tabContentView,
								   CGFloat tabChromeHeight,
								   BOOL animate);

/// `NSSavePanel` / `NSOpenPanel`에 허용 확장자 목록을 `UTType` 기반으로 설정한다.
void macmodal_set_allowed_extensions(NSSavePanel *panel, NSArray<NSString *> *extensions);

#endif
