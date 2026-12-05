/// How often the app polls the release feed for a newer version.
///
/// [staleness] is the minimum age of the last successful check before a launch
/// check runs again; `null` disables automatic checks entirely. [period] is the
/// interval of the timer that keeps checking while the app stays open.
enum UpdateCheckFrequency {
  onLaunch('每次启动', Duration.zero, null),
  daily('每天', Duration(days: 1), Duration(days: 1)),
  every3Days('每 3 天', Duration(days: 3), Duration(days: 3)),
  weekly('每周', Duration(days: 7), Duration(days: 7)),
  never('从不', null, null);

  const UpdateCheckFrequency(this.label, this.staleness, this.period);

  final String label;
  final Duration? staleness;
  final Duration? period;

  static UpdateCheckFrequency fromStorage(String? name) => values.firstWhere(
    (frequency) => frequency.name == name,
    orElse: () => UpdateCheckFrequency.daily,
  );
}
