import 'package:flutter/material.dart';

import 'experiment_runner.dart';

/// Starts the runs and shows how far they are.
class ExperimentPage extends StatefulWidget {
  const ExperimentPage({super.key, required this.runner, required this.firstBatch});

  final ExperimentRunner runner;

  /// How many runs of the plan belong to the first batch.
  final int firstBatch;

  @override
  State<ExperimentPage> createState() => _ExperimentPageState();
}

class _ExperimentPageState extends State<ExperimentPage> {
  ExperimentRunner get _runner => widget.runner;
  List<int>? _open;

  @override
  void initState() {
    super.initState();
    _count();
  }

  @override
  void dispose() {
    _runner.dispose();
    super.dispose();
  }

  Future<void> _count() async {
    final open = await _runner.openRuns();
    if (mounted) setState(() => _open = open);
  }

  Future<void> _start({int? first}) async {
    await _runner.run(first: first);
    await _count();
  }

  Future<void> _startOver() async {
    await _runner.startOver();
    await _count();
  }

  @override
  Widget build(BuildContext context) {
    final open = _open ?? const [];
    final inFirst = open.where((i) => i < widget.firstBatch).length;
    return ListenableBuilder(
      listenable: _runner,
      builder: (context, _) => PopScope(
        canPop: !_runner.running,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Experiment M1'),
            automaticallyImplyLeading: !_runner.running,
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text('${_runner.files.length} files, '
                    '${open.length} of ${_runner.plan.length} runs to do'),
                const SizedBox(height: 12),
                Text(_runner.status,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                if (_runner.running)
                  const LinearProgressIndicator()
                else ...[
                  if (inFirst > 0)
                    FilledButton(
                      onPressed: () => _start(first: widget.firstBatch),
                      child: Text('Start the first batch ($inFirst runs)'),
                    )
                  else
                    FilledButton(
                      onPressed: open.isEmpty ? null : _start,
                      child: Text('Start the second batch (${open.length} runs)'),
                    ),
                  TextButton(
                    onPressed: _open == null ? null : _startOver,
                    child: const Text('Start over from run 1'),
                  ),
                ],
                const SizedBox(height: 20),
                for (final line in _runner.results)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(line),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
