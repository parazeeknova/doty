fn main() -> std::io::Result<()> {
    if let Some(battery) = wabi::battery_snapshot() {
        wabi::battery_history::record(&battery)?;
    }
    Ok(())
}
