#pragma once

/// Runs Swift's main actor as soon as it has something to do, from the message loop of the calling
/// thread, the main one (#497). Once. False when Windows refused: swift-winui's timer still serves
/// it, late.
int polyvibe_main_queue_serve(void);
