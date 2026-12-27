//! Arke: what is behind a window, blurred by the system and nothing else
//! (`WindowBackgroundAppearance::LiveGlass`).
//!
//! The blur accent (`Blurred`) and the Acrylic backdrop mix a color of their own in: white behind
//! the window comes out gray. The host backdrop brush of `Windows.UI.Composition` gives the blur
//! as it is. It fills a visual of its own on the window's lower composition target, under the
//! scene (`DirectComposition`, on the upper one). Blurring averages colors toward gray, so the
//! saturation is raised a little. The approach, and the shape of the effect node, are those of
//! Smooth's `compose` crate (https://github.com/fursonek/smooth, MIT OR Apache-2.0).

use std::{cell::RefCell, mem::ManuallyDrop};

use anyhow::{Context as _, Result};
use windows::{
    Foundation::{IPropertyValue, PropertyValue},
    Graphics::Effects::{
        IGraphicsEffect, IGraphicsEffect_Impl, IGraphicsEffectSource, IGraphicsEffectSource_Impl,
    },
    System::{DispatcherQueue, DispatcherQueueController},
    UI::Composition::{
        CompositionEffectSourceParameter, Compositor, Desktop::DesktopWindowTarget,
    },
    Win32::{
        Foundation::{E_INVALIDARG, HWND},
        Graphics::{
            Direct2D::CLSID_D2D1Saturation,
            Dwm::{DWMWA_USE_HOSTBACKDROPBRUSH, DwmSetWindowAttribute},
        },
        System::WinRT::{
            Composition::ICompositorDesktopInterop,
            CreateDispatcherQueueController, DQTAT_COM_NONE, DQTYPE_THREAD_CURRENT,
            DispatcherQueueOptions,
            Graphics::Direct2D::{
                GRAPHICS_EFFECT_PROPERTY_MAPPING, IGraphicsEffectD2D1Interop,
                IGraphicsEffectD2D1Interop_Impl,
            },
        },
    },
    core::{BOOL, GUID, HSTRING, Interface, PCWSTR, h, implement},
};
use windows_numerics::Vector2;

/// How much more saturated the blur is than what is behind.
const SATURATION: f32 = 1.35;

/// The compositor and the dispatcher queue it needs on its thread. Never dropped: the thread's
/// locals go after COM has, and the process ends then anyway.
struct Shared {
    compositor: Compositor,
    _queue: Option<DispatcherQueueController>,
}

thread_local! {
    static SHARED: RefCell<Option<ManuallyDrop<Shared>>> = const { RefCell::new(None) };
}

/// This thread's compositor, made the first time a window asks for glass.
fn compositor() -> Result<Compositor> {
    SHARED.with_borrow_mut(|shared| {
        if let Some(shared) = shared {
            return Ok(shared.compositor.clone());
        }
        let queue = if DispatcherQueue::GetForCurrentThread().is_ok() {
            None
        } else {
            let options = DispatcherQueueOptions {
                dwSize: size_of::<DispatcherQueueOptions>() as u32,
                threadType: DQTYPE_THREAD_CURRENT,
                // The platform has initialized COM on this thread already (`OleInitialize`).
                apartmentType: DQTAT_COM_NONE,
            };
            Some(
                unsafe { CreateDispatcherQueueController(options) }
                    .context("Creating the dispatcher queue")?,
            )
        };
        let compositor = Compositor::new().context("Creating the compositor")?;
        *shared = Some(ManuallyDrop::new(Shared {
            compositor: compositor.clone(),
            _queue: queue,
        }));
        Ok(compositor)
    })
}

/// The glass under one window's scene; gone when dropped.
pub(crate) struct Glass {
    hwnd: HWND,
    target: DesktopWindowTarget,
}

impl Glass {
    pub(crate) fn new(hwnd: HWND) -> Result<Self> {
        let compositor = compositor()?;
        // The lower target: the scene has the upper one.
        let target = unsafe {
            compositor
                .cast::<ICompositorDesktopInterop>()?
                .CreateDesktopWindowTarget(hwnd, false)
        }
        .context("Creating the glass's composition target")?;
        // From here on dropping it undoes what was done.
        let glass = Self { hwnd, target };
        allow_host_backdrop(hwnd, true).context("Allowing the host backdrop")?;

        let behind = h!("behind");
        let source: IGraphicsEffectSource =
            CompositionEffectSourceParameter::Create(behind)?.cast()?;
        let effect: IGraphicsEffect = Saturation { source }.into();
        let brush = compositor.CreateEffectFactory(&effect)?.CreateBrush()?;
        brush.SetSourceParameter(behind, &compositor.CreateHostBackdropBrush()?)?;

        let visual = compositor.CreateSpriteVisual()?;
        // As large as the window, whatever its size becomes.
        visual.SetRelativeSizeAdjustment(Vector2 { X: 1., Y: 1. })?;
        visual.SetBrush(&brush)?;
        glass.target.SetRoot(&visual)?;
        Ok(glass)
    }
}

impl Drop for Glass {
    fn drop(&mut self) {
        // The target holds its window's lower slot until it is closed, not until the last
        // reference goes.
        if let Err(error) = self.target.Close() {
            log::debug!("closing the glass: {error}");
        }
        if let Err(error) = allow_host_backdrop(self.hwnd, false) {
            log::debug!("the window's host backdrop stays allowed: {error}");
        }
    }
}

/// Windows 11 gives a window's host backdrop brush what is behind it only with this set.
fn allow_host_backdrop(hwnd: HWND, on: bool) -> windows::core::Result<()> {
    let on = BOOL::from(on);
    unsafe {
        DwmSetWindowAttribute(
            hwnd,
            DWMWA_USE_HOSTBACKDROPBRUSH,
            &on as *const _ as *const _,
            size_of_val(&on) as u32,
        )
    }
}

/// Direct2D's saturation effect as the compositor wants an effect described: which one it is, its
/// properties by index, and its source.
#[implement(IGraphicsEffect, IGraphicsEffectSource, IGraphicsEffectD2D1Interop)]
struct Saturation {
    source: IGraphicsEffectSource,
}

impl IGraphicsEffect_Impl for Saturation_Impl {
    fn Name(&self) -> windows::core::Result<HSTRING> {
        Ok(HSTRING::new())
    }

    fn SetName(&self, _: &HSTRING) -> windows::core::Result<()> {
        Ok(())
    }
}

impl IGraphicsEffectSource_Impl for Saturation_Impl {}

impl IGraphicsEffectD2D1Interop_Impl for Saturation_Impl {
    fn GetEffectId(&self) -> windows::core::Result<GUID> {
        Ok(CLSID_D2D1Saturation)
    }

    fn GetNamedPropertyMapping(
        &self,
        _: &PCWSTR,
        _: *mut u32,
        _: *mut GRAPHICS_EFFECT_PROPERTY_MAPPING,
    ) -> windows::core::Result<()> {
        Err(E_INVALIDARG.into())
    }

    fn GetPropertyCount(&self) -> windows::core::Result<u32> {
        Ok(1)
    }

    fn GetProperty(&self, index: u32) -> windows::core::Result<IPropertyValue> {
        if index == 0 {
            PropertyValue::CreateSingle(SATURATION)?.cast()
        } else {
            Err(E_INVALIDARG.into())
        }
    }

    fn GetSource(&self, _: u32) -> windows::core::Result<IGraphicsEffectSource> {
        Ok(self.source.clone())
    }

    fn GetSourceCount(&self) -> windows::core::Result<u32> {
        Ok(1)
    }
}
