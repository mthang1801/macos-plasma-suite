//! `org.macosglass.Agent.Tools1`: where this program is, for the subcommands.

use zbus::Connection;

pub const OBJECT_PATH: &str = "/org/macosglass/Agent/Tools";
pub const INTERFACE: &str = "org.macosglass.Agent.Tools1";

/// The object at [`OBJECT_PATH`]. Nothing in it ever changes.
#[derive(Debug)]
struct Tools {
    program: String,
}

#[zbus::interface(name = "org.macosglass.Agent.Tools1")]
impl Tools {
    #[zbus(property(emits_changed_signal = "const"))]
    fn ready(&self) -> bool {
        true
    }

    #[zbus(property(emits_changed_signal = "const"))]
    fn last_error(&self) -> String {
        String::new()
    }

    #[zbus(property(emits_changed_signal = "const"))]
    fn program(&self) -> String {
        self.program.clone()
    }
}

/// Puts the object on the bus. `program` is the path of this program.
pub async fn serve(connection: &Connection, program: String) -> zbus::Result<()> {
    let server = connection.object_server();
    server.at(OBJECT_PATH, Tools { program }).await?;
    Ok(())
}
