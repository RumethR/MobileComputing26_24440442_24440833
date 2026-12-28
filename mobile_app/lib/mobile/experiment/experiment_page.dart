import 'package:flutter/material.dart';

import 'experiment_plan.dart';
import 'experiment_runner.dart';

/// Starts the runs and shows how far they are.
class ExperimentPage extends StatefulWidget {
  const ExperimentPage({super.key, required this.runner});

  final ExperimentRunner runner;

  @override
  State<ExperimentPage> createState() => _ExperimentPageState();
}

class _ExperimentPageState extends State<ExperimentPage> {
  ExperimentRunner get _runner => widget.runner;
  Experiment get _experiment => _runner.experiment;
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
    final inFirst = open.where((i) => i < _experiment.firstBatch).length;
    final count = _runner.files.length;
    final problem = _experiment.expectCut && count != 1
        ? 'Go back and pick exactly one video.'
        : _experiment.photosOnly && count < 2
        ? 'Go back and pick at least two photos.'
        : _experiment.mediaSet != null && count != _experiment.mediaSet!.length
        ? 'Go back and pick ${_experiment.mediaSet!.join(', ')}.'
        : null;
    return ListenableBuilder(
      listenable: _runner,
      builder: (context, _) => PopScope(
        canPop: !_runner.running,
        child: Scaffold(
          appBar: AppBar(
            title: Text('Experiment ${_experiment.id.toUpperCase()}'),
            automaticallyImplyLeading: !_runner.running,
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  '${_runner.files.length} files, '
                  '${open.length} of ${_runner.plan.length} runs to do',
                ),
                const SizedBox(height: 12),
                Text(
                  _runner.status,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                if (_runner.running)
                  const LinearProgressIndicator()
                else ...[
                  if (problem != null)
                    Text(problem)
                  else if (inFirst > 0)
                    FilledButton(
                      onPressed: () => _start(first: _experiment.firstBatch),
                      child: Text('Start $inFirst runs'),
                    )
                  else
                    FilledButton(
                      onPressed: open.isEmpty ? null : _start,
                      child: Text('Start the other ${open.length} runs'),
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
