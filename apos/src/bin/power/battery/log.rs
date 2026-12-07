fn main() -> std::io::Result<()> {
    if let Some(battery) = apos::battery_snapshot() {
        apos::battery_history::record(&battery)?;
    }
    Ok(())
}
