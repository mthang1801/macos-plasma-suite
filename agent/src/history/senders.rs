//! From what was heard to what is stored: the text work and the look into the
//! installed applications and Plasma's settings. All of it reads files, so it
//! belongs to the thread of the store.

use std::path::{Path, PathBuf};

use super::markup;
use super::settings::{Apps, Excluded, app_key};
use super::store::{Event, Incoming};
use super::watcher::{Heard, Held, Raw};

/// Characters of a title, an app name and an icon.
pub(super) const MAX_TITLE: usize = 512;

/// What is known of the senders: the installed applications and what Plasma
/// keeps out of its history.
#[derive(Debug)]
pub struct Senders {
    apps: Apps,
    excluded: Excluded,
}

impl Senders {
    pub fn new(data_dirs: Vec<PathBuf>, config_dir: &Path) -> Self {
        Self {
            apps: Apps::new(data_dirs),
            excluded: Excluded::new(config_dir),
        }
    }

    /// What the store is to hear of a batch, in its order. Plasma's settings
    /// are looked at once for all of it.
    pub fn events(&mut self, batch: &[Heard]) -> Vec<Event> {
        self.excluded.refresh();
        self.apps.forget_missing();
        batch
            .iter()
            .filter_map(|heard| match heard {
                Heard::Owner { bus_id, name } => Some(Event::Owner {
                    bus_id: bus_id.clone(),
                    name: name.clone(),
                }),
                Heard::Notify(new) => self.event(new, markup::body),
                Heard::Closed(number) => Some(Event::Closed(*number)),
            })
            .collect()
    }

    /// What the store is to take of messages that it missed, each with the
    /// time it was created: the way of what is heard, but their texts are as
    /// Plasma's list holds them.
    pub fn missed(&mut self, messages: &[Held]) -> Vec<(Incoming, i64)> {
        self.excluded.refresh();
        self.apps.forget_missing();
        messages
            .iter()
            .filter_map(|held| match self.event(&held.raw, markup::cleaned)? {
                Event::Notify(new) => Some((new, held.created_ms)),
                _ => None,
            })
            .collect()
    }

    /// What the store is to hear of a `Notify`, its text made with `body`.
    fn event(&mut self, new: &Raw, body: fn(&str) -> String) -> Option<Event> {
        // Plasma keeps no transient message, so the one it replaces goes.
        if new.transient {
            return new.replaces.then_some(Event::Closed(new.id));
        }
        let desktop_entry = self.apps.desktop_entry(&new.desktop_entry);
        let rc = &new.notify_rc;
        if self.excluded.excludes(&desktop_entry, rc) {
            return None;
        }
        let app_name = markup::cut(&new.app_name, MAX_TITLE);
        let origin = markup::cut(&new.origin, MAX_TITLE);
        let icon = self
            .apps
            .icon(&new.image, &new.app_icon, &desktop_entry, rc);
        Some(Event::Notify(Incoming {
            plasma_id: new.id,
            replaces: new.replaces,
            app: app_key(&desktop_entry, &app_name, &origin),
            app_name,
            desktop_entry,
            icon: markup::cut(&icon, MAX_TITLE),
            summary: markup::cut(&new.summary, MAX_TITLE),
            body: body(&new.body),
            critical: new.critical,
            time_ms: new.time_ms,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn heard() -> Raw {
        Raw {
            id: 9,
            app_name: "App\u{1}".to_string(),
            summary: format!("<{}", "t".repeat(600)),
            body: "a <b>b</b> <x>c</x>".to_string(),
            time_ms: 77,
            ..Raw::default()
        }
    }

    fn senders() -> Senders {
        Senders::new(Vec::new(), Path::new("/nonexistent"))
    }

    #[test]
    fn a_notification_becomes_an_event() {
        let events = senders().events(&[Heard::Notify(heard())]);
        let [Event::Notify(new)] = events.as_slice() else {
            panic!("{events:?}");
        };
        assert_eq!((new.plasma_id, new.replaces, new.time_ms), (9, false, 77));
        assert_eq!(new.app, "App\n");
        assert_eq!(new.icon, "preferences-desktop-notification-bell");
        assert_eq!(new.summary, format!("<{}…", "t".repeat(510)));
        assert_eq!(new.body, "a <b>b</b> c");
        assert!(!new.critical);
    }

    #[test]
    fn a_batch_keeps_its_order_and_a_transient_message_takes_with_it() {
        let transient = |replaces| {
            Heard::Notify(Raw {
                transient: true,
                replaces,
                ..heard()
            })
        };
        let events = senders().events(&[
            Heard::Owner {
                bus_id: "bus".to_string(),
                name: ":1.2".to_string(),
            },
            transient(false),
            transient(true),
            Heard::Closed(3),
        ]);
        assert!(
            matches!(
                events.as_slice(),
                [Event::Owner { .. }, Event::Closed(9), Event::Closed(3)]
            ),
            "{events:?}"
        );
    }
}
