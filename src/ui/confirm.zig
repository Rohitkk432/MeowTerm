//! The old modal NSAlert questions are gone: every question is now drawn inside the window by the
//! overlay kit (ui/overlay.zig). This flag is set only by the self test driver (src/testing/selftest.zig):
//! `overlay.confirm` then answers at once with its value, so a check that closes a busy tab does not
//! wait for a click. Null in normal use.
pub var auto_answer: ?bool = null;
