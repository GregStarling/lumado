$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Speech
$engine = [System.Speech.Recognition.SpeechRecognitionEngine]::new()
try {
  $engine.LoadGrammar([System.Speech.Recognition.DictationGrammar]::new())
  $engine.SetInputToWaveFile((Join-Path $PWD 'speech.wav'))
  $culture = [System.Globalization.CultureInfo]::InvariantCulture
  while ($null -ne ($line = $engine.Recognize())) {
    $start = $line.Audio.AudioPosition.TotalSeconds
    $end = $start + $line.Audio.Duration.TotalSeconds
    Write-Output ($start.ToString('F3',$culture) + ' ' + $end.ToString('F3',$culture) + ' ' + $line.Text)
  }
} finally {
  $engine.Dispose()
}
