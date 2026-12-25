# ADR 0001 · Native mobile clients

Accepted 14 December 2026.

## Decision

Build mobile v1 for iPhone in Swift using SwiftUI. Use Apple frameworks for platform behavior, with UIKit interoperability where an integration needs it. The Android app is a separate native client after v1, with Kotlin and Jetpack Compose as the proposed starting point for that phase. Flutter is out of scope for PartRun mobile. The workstation component in scope for v1 is a headless agent bridge.

## Why

The highest-frequency flows take place at a shop counter and on the move. They depend on a responsive local list, camera or photo picker, system navigation handoff, notification actions, location permissions, and reliable recovery when the app is suspended. Native implementation lets v1 exercise those interactions on real iPhones while concentrating a small team's delivery and QA effort on one device platform.

## Deployment floor

iOS 18, since 23 December 2026. The owner approved it for the 3D build viewer on 21 December, because RealityKit's `RealityView` needs iOS 18 on iPhone. The prototype started at iOS 17.

## Shared boundary

Share API and event schemas, authenticated project and agent actions, server-side domain rules, sync semantics, deep-link targets, acceptance fixtures, and semantic design tokens. Each mobile client owns its storage implementation, outbox execution, navigation, rendering, and OS integrations. Record behavior in cross-client fixtures whenever a change affects quantities, conflicts, or replay. The Android client will use those fixtures to prove parity for the field workflow.

This choice entails separate UI code and separate device QA when Android starts. Set the iOS deployment target and signing workflow in [PR-01](../development-plan.md#work-items-and-dependencies) after checking the intended test devices and the Xcode runner.
