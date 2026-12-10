<?php

namespace PANDORA\System;

/**
 * Self-contained, streaming CSV diagnostic and cleaning service.
 * Strictly compatible with PHP 7.3–8.4 with zero external dependencies and
 * bounded memory usage suitable for default 128M PHP-FPM deployments.
 */
class CsvDoctorService
{
    /** @var array<string, bool> */
    public const UNAMBIGUOUS_NA_TOKENS = [
        'na' => true,
        'n/a' => true,
        'n.a.' => true,
        'nan' => true,
        'naan' => true,
        '-nan' => true,
        '+nan' => true,
        '<na>' => true,
        'null' => true,
        'none' => true,
        'missing' => true,
        'miss' => true,
        '#n/a' => true,
        '#n/a n/a' => true,
        '#na' => true,
        '#value!' => true,
        '#ref!' => true,
        '#div/0!' => true,
        '#name?' => true,
        '#num!' => true,
        '#null!' => true,
        '#getting_data' => true,
        '#spill!' => true,
        '#calc!' => true,
        '-1.#ind' => true,
        '-1.#qnan' => true,
        '1.#ind' => true,
        '1.#qnan' => true,
    ];

    /** @var array<string, bool> */
    public const NUMERIC_ONLY_NA_TOKENS = [
        '.' => true,
        '-' => true,
        '--' => true,
        '---' => true,
        "\xE2\x80\x93" => true, // en-dash –
        "\xE2\x80\x94" => true, // em-dash —
        '?' => true,
        '*' => true,
        'nd' => true,
        'n.d.' => true,
        'n/d' => true,
        'unk' => true,
        'unknown' => true,
        'n.a' => true,
    ];

    /** @var array<string, bool> */
    public const INFINITY_TOKENS = [
        'inf' => true,
        '+inf' => true,
        '-inf' => true,
        'infinity' => true,
        '+infinity' => true,
        '-infinity' => true,
        '1.#inf' => true,
        '-1.#inf' => true,
    ];

    /** @var string[] */
    public const SENTINEL_CANDIDATES = [
        '-999',
        '-9999',
        '-999.9',
        '9999',
        '99999',
        '-99',
    ];

    /** @var int */
    private const MAX_DEDUP_HASHES = 250000;

    /** @var int */
    private const MAX_TRANSPOSE_CELLS = 2000000;

    /** @var int */
    private const MAX_MULTILINE_LINES = 64;

    /** @var int */
    private const MAX_MULTILINE_BYTES = 2097152;

    /** @var int */
    private const MAX_LABEL_KEYS = 50;

    /** @var int */
    private const MAX_COLUMN_DIAGNOSTICS = 500;

    /** @var array<string, array> */
    private const BOOLEAN_LEXICON = [
        'true' => ['canonical' => 'Yes', 'family' => 'word_tf'],
        'false' => ['canonical' => 'No', 'family' => 'word_tf'],
        'yes' => ['canonical' => 'Yes', 'family' => 'word_yn'],
        'no' => ['canonical' => 'No', 'family' => 'word_yn'],
        't' => ['canonical' => 'Yes', 'family' => 'char_tf'],
        'f' => ['canonical' => 'No', 'family' => 'char_tf'],
        '1' => ['canonical' => 'Yes', 'family' => 'num_01'],
        '0' => ['canonical' => 'No', 'family' => 'num_01'],
    ];

    /** @var array<string, bool> */
    private const SYMBOLIC_CENSORED_TOKENS = [
        '<lod' => true,
        '<loq' => true,
        '<lloq' => true,
        '<=lod' => true,
        'bdl' => true,
        'blq' => true,
        'below lod' => true,
        'below detection' => true,
        '>uloq' => true,
        'above uloq' => true,
        'undetected' => true,
    ];

    /** @var string[] */
    private const CANDIDATE_DELIMITERS = [',', ';', "\t", '|'];

    /** @var string[] */
    private const PREPROCESS_ORDER = [
        'asinh5',
        'asinh150',
        'log2_lod',
        'clr',
        'zv',
        'nzv',
        'medianImpute',
        'knnImpute',
        'YeoJohnson',
        'center',
        'scale',
        'corr',
    ];

    /**
     * Normalize raw user/API options onto the shared CsvDoctor options contract.
     *
     * @param array $raw
     * @return array
     */
    public function normalizeOptions(array $raw): array
    {
        $delimiter = 'auto';
        if (isset($raw['delimiter']) && is_string($raw['delimiter'])) {
            $d = $raw['delimiter'];
            if ($d === '\\t' || strtolower($d) === 'tab') {
                $d = "\t";
            }
            if ($d === 'auto' || in_array($d, self::CANDIDATE_DELIMITERS, true)) {
                $delimiter = $d;
            }
        }

        $skipRows = null;
        if (array_key_exists('skip_rows', $raw) && $raw['skip_rows'] !== null && $raw['skip_rows'] !== '') {
            if (is_numeric($raw['skip_rows'])) {
                $skipInt = (int) $raw['skip_rows'];
                if ($skipInt < 0) {
                    $skipInt = 0;
                } elseif ($skipInt > 50) {
                    $skipInt = 50;
                }
                $skipRows = $skipInt;
            }
        }

        $customNa = [];
        if (isset($raw['custom_na_tokens'])) {
            $items = is_array($raw['custom_na_tokens'])
                ? $raw['custom_na_tokens']
                : (is_string($raw['custom_na_tokens']) ? explode(',', $raw['custom_na_tokens']) : []);
            $seen = [];
            foreach ($items as $tok) {
                if (!is_scalar($tok)) {
                    continue;
                }
                $t = trim((string) $tok);
                if ($t === '') {
                    continue;
                }
                $low = $this->toLower($t);
                if (!isset($seen[$low])) {
                    $seen[$low] = true;
                    $customNa[] = $t;
                    if (count($customNa) >= 100) {
                        break;
                    }
                }
            }
        }

        $headerOverride = null;
        if (isset($raw['header_override']) && is_array($raw['header_override']) && count($raw['header_override']) > 0) {
            $headerOverride = [];
            foreach (array_values($raw['header_override']) as $h) {
                $headerOverride[] = is_scalar($h) ? (string) $h : '';
            }
        }

        $censoredPolicy = 'keep';
        if (isset($raw['censored_policy']) && is_string($raw['censored_policy'])) {
            $cp = strtolower(trim($raw['censored_policy']));
            if (in_array($cp, ['keep', 'na', 'half_lod'], true)) {
                $censoredPolicy = $cp;
            }
        }

        $sentinelValues = [];
        if (isset($raw['sentinel_values'])) {
            $items = is_array($raw['sentinel_values'])
                ? $raw['sentinel_values']
                : (is_string($raw['sentinel_values']) ? explode(',', $raw['sentinel_values']) : []);
            $seenSent = [];
            foreach ($items as $sv) {
                if (!is_scalar($sv)) {
                    continue;
                }
                $s = trim((string) $sv);
                if ($s !== '' && $this->isStandardNumber($s) && !isset($seenSent[$s])) {
                    $seenSent[$s] = true;
                    $sentinelValues[] = $s;
                    if (count($sentinelValues) >= 50) {
                        break;
                    }
                }
            }
        }

        $dropHighNa = 0;
        if (isset($raw['drop_high_na_threshold']) && is_numeric($raw['drop_high_na_threshold'])) {
            $thr = (int) $raw['drop_high_na_threshold'];
            if (in_array($thr, [0, 50, 70, 90], true)) {
                $dropHighNa = $thr;
            }
        }

        return [
            'delimiter' => $delimiter,
            'skip_rows' => $skipRows,
            'custom_na_tokens' => $customNa,
            'header_override' => $headerOverride,
            'standardize_na' => $this->toBool(isset($raw['standardize_na']) ? $raw['standardize_na'] : null, true),
            'convert_inf' => $this->toBool(isset($raw['convert_inf']) ? $raw['convert_inf'] : null, true),
            'fix_decimal_comma' => $this->toBool(isset($raw['fix_decimal_comma']) ? $raw['fix_decimal_comma'] : null, true),
            'strip_thousands' => $this->toBool(isset($raw['strip_thousands']) ? $raw['strip_thousands'] : null, true),
            'trim_whitespace' => $this->toBool(isset($raw['trim_whitespace']) ? $raw['trim_whitespace'] : null, true),
            'fix_headers' => $this->toBool(isset($raw['fix_headers']) ? $raw['fix_headers'] : null, true),
            'drop_empty_rows' => $this->toBool(isset($raw['drop_empty_rows']) ? $raw['drop_empty_rows'] : null, true),
            'drop_empty_cols' => $this->toBool(isset($raw['drop_empty_cols']) ? $raw['drop_empty_cols'] : null, true),
            'fix_ragged_rows' => $this->toBool(isset($raw['fix_ragged_rows']) ? $raw['fix_ragged_rows'] : null, true),
            'strip_units' => $this->toBool(isset($raw['strip_units']) ? $raw['strip_units'] : null, false),
            'censored_policy' => $censoredPolicy,
            'coerce_mixed_numeric' => $this->toBool(isset($raw['coerce_mixed_numeric']) ? $raw['coerce_mixed_numeric'] : null, false),
            'sentinel_values' => $sentinelValues,
            'merge_label_variants' => $this->toBool(isset($raw['merge_label_variants']) ? $raw['merge_label_variants'] : null, false),
            'standardize_booleans' => $this->toBool(isset($raw['standardize_booleans']) ? $raw['standardize_booleans'] : null, false),
            'deduplicate_rows' => $this->toBool(isset($raw['deduplicate_rows']) ? $raw['deduplicate_rows'] : null, false),
            'drop_constant_cols' => $this->toBool(isset($raw['drop_constant_cols']) ? $raw['drop_constant_cols'] : null, false),
            'drop_high_na_threshold' => $dropHighNa,
            'sanitize_header_chars' => $this->toBool(isset($raw['sanitize_header_chars']) ? $raw['sanitize_header_chars'] : null, false),
            'transpose' => $this->toBool(isset($raw['transpose']) ? $raw['transpose'] : null, false),
        ];
    }

    /**
     * Stream source file to UTF-8 with LF line endings and stripped BOM / NUL bytes.
     *
     * @param string $srcPath
     * @param string $dstPath
     * @return array
     */
    public function normalizeEncodingToTempFile(string $srcPath, string $dstPath): array
    {
        if (!is_file($srcPath) || !is_readable($srcPath)) {
            throw new \RuntimeException('Source file is missing or not readable.');
        }

        $src = @fopen($srcPath, 'rb');
        if ($src === false) {
            throw new \RuntimeException('Failed to open source file for reading.');
        }

        $dst = @fopen($dstPath, 'wb');
        if ($dst === false) {
            fclose($src);
            throw new \RuntimeException('Failed to open temporary file for writing.');
        }

        try {
            $head = fread($src, 65536);
            if ($head === false) {
                $head = '';
            }

            $encoding = 'UTF-8';
            $hasBom = false;
            $startOffset = 0;

            if (strncmp($head, "\xEF\xBB\xBF", 3) === 0) {
                $encoding = 'UTF-8';
                $hasBom = true;
                $startOffset = 3;
            } elseif (strncmp($head, "\xFF\xFE", 2) === 0) {
                $encoding = 'UTF-16LE';
                $hasBom = true;
                $startOffset = 2;
            } elseif (strncmp($head, "\xFE\xFF", 2) === 0) {
                $encoding = 'UTF-16BE';
                $hasBom = true;
                $startOffset = 2;
            } elseif (strlen($head) >= 8) {
                $sampleLen = min(strlen($head), 4096);
                $evenNuls = 0;
                $oddNuls = 0;
                $pairs = (int) floor($sampleLen / 2);
                for ($i = 0; $i < $pairs * 2; $i += 2) {
                    if ($head[$i] === "\x00") {
                        $evenNuls++;
                    }
                    if ($head[$i + 1] === "\x00") {
                        $oddNuls++;
                    }
                }
                if ($pairs > 0) {
                    if (($oddNuls / $pairs) >= 0.30 && ($evenNuls / $pairs) < 0.02) {
                        $encoding = 'UTF-16LE';
                    } elseif (($evenNuls / $pairs) >= 0.30 && ($oddNuls / $pairs) < 0.02) {
                        $encoding = 'UTF-16BE';
                    }
                }
            }

            $restartedAsCp1252 = false;
            $hasNul = false;
            $lfCount = 0;
            $crlfCount = 0;
            $crCount = 0;

            while (true) {
                fseek($src, $startOffset);
                ftruncate($dst, 0);
                rewind($dst);

                $hasNul = false;
                $lfCount = 0;
                $crlfCount = 0;
                $crCount = 0;
                $pendingCr = false;
                $byteCarry = '';
                $hadNonAsciiUtf8 = false;
                $needCp1252Restart = false;

                while (!feof($src)) {
                    $chunk = fread($src, 65536);
                    if ($chunk === false) {
                        break;
                    }
                    if ($chunk === '') {
                        continue;
                    }
                    $isEof = feof($src);
                    $data = $byteCarry . $chunk;
                    $byteCarry = '';

                    if ($encoding === 'UTF-16LE' || $encoding === 'UTF-16BE') {
                        if (!$isEof) {
                            $len = strlen($data);
                            if (($len & 1) === 1) {
                                $byteCarry = $data[$len - 1];
                                $data = substr($data, 0, $len - 1);
                                $len--;
                            }
                            if ($len >= 2) {
                                $hiByte = ($encoding === 'UTF-16LE') ? ord($data[$len - 1]) : ord($data[$len - 2]);
                                if ($hiByte >= 0xD8 && $hiByte <= 0xDB) {
                                    $byteCarry = substr($data, $len - 2) . $byteCarry;
                                    $data = substr($data, 0, $len - 2);
                                }
                            }
                        } elseif ((strlen($data) & 1) === 1) {
                            $data = substr($data, 0, -1);
                        }
                        $utf8 = ($data !== '') ? $this->convertEncodingChunk($data, $encoding) : '';
                    } elseif ($encoding === 'UTF-8') {
                        if (!$isEof) {
                            $split = $this->splitTrailingUtf8($data);
                            $data = $split[0];
                            $byteCarry = $split[1];
                        }
                        if ($data !== '' && preg_match('//u', $data) !== 1) {
                            $encoding = 'Windows-1252';
                            if ($hadNonAsciiUtf8 && !$restartedAsCp1252) {
                                $restartedAsCp1252 = true;
                                $needCp1252Restart = true;
                                break;
                            }
                            $utf8 = $this->convertEncodingChunk($data, 'Windows-1252');
                        } else {
                            if ($data !== '' && preg_match('/[\x80-\xFF]/', $data) === 1) {
                                $hadNonAsciiUtf8 = true;
                            }
                            $utf8 = $data;
                        }
                    } else {
                        $utf8 = $this->convertEncodingChunk($data, 'Windows-1252');
                    }

                    if ($utf8 === '') {
                        continue;
                    }

                    if (strpos($utf8, "\x00") !== false) {
                        $hasNul = true;
                        $utf8 = str_replace("\x00", '', $utf8);
                        if ($utf8 === '') {
                            continue;
                        }
                    }

                    if ($pendingCr) {
                        if ($utf8[0] === "\n") {
                            $crlfCount++;
                            $utf8 = substr($utf8, 1);
                        } else {
                            $crCount++;
                        }
                        if (fwrite($dst, "\n") === false) {
                            throw new \RuntimeException('Failed writing normalized temporary file.');
                        }
                        $pendingCr = false;
                        if ($utf8 === '') {
                            continue;
                        }
                    }

                    $uLen = strlen($utf8);
                    if ($utf8[$uLen - 1] === "\r") {
                        $pendingCr = true;
                        $utf8 = substr($utf8, 0, $uLen - 1);
                    }

                    if ($utf8 !== '') {
                        $cCrlf = substr_count($utf8, "\r\n");
                        $cCr = substr_count($utf8, "\r") - $cCrlf;
                        $cLf = substr_count($utf8, "\n") - $cCrlf;
                        $crlfCount += $cCrlf;
                        $crCount += $cCr;
                        $lfCount += $cLf;

                        if ($cCrlf > 0 || $cCr > 0) {
                            $utf8 = str_replace(["\r\n", "\r"], "\n", $utf8);
                        }
                        if (fwrite($dst, $utf8) === false) {
                            throw new \RuntimeException('Failed writing normalized temporary file.');
                        }
                    }
                }

                if ($needCp1252Restart) {
                    continue;
                }

                if ($byteCarry !== '') {
                    if ($encoding === 'UTF-8') {
                        $encoding = 'Windows-1252';
                        if ($hadNonAsciiUtf8 && !$restartedAsCp1252) {
                            $restartedAsCp1252 = true;
                            continue;
                        }
                        $tail = $this->convertEncodingChunk($byteCarry, 'Windows-1252');
                    } elseif ($encoding === 'Windows-1252') {
                        $tail = $this->convertEncodingChunk($byteCarry, 'Windows-1252');
                    } else {
                        $tail = '';
                    }
                    if ($tail !== '') {
                        if (strpos($tail, "\x00") !== false) {
                            $hasNul = true;
                            $tail = str_replace("\x00", '', $tail);
                        }
                        if ($pendingCr) {
                            $crCount++;
                            fwrite($dst, "\n");
                            $pendingCr = false;
                        }
                        if ($tail !== '' && fwrite($dst, $tail) === false) {
                            throw new \RuntimeException('Failed writing normalized temporary file.');
                        }
                    }
                }

                if ($pendingCr) {
                    $crCount++;
                    if (fwrite($dst, "\n") === false) {
                        throw new \RuntimeException('Failed writing normalized temporary file.');
                    }
                }

                break;
            }

            $flavors = ($lfCount > 0 ? 1 : 0) + ($crlfCount > 0 ? 1 : 0) + ($crCount > 0 ? 1 : 0);
            if ($flavors >= 2) {
                $lineEndings = 'mixed';
            } elseif ($crlfCount > 0) {
                $lineEndings = 'CRLF';
            } elseif ($crCount > 0) {
                $lineEndings = 'CR';
            } else {
                $lineEndings = 'LF';
            }

            return [
                'encoding' => $encoding,
                'has_bom' => $hasBom,
                'has_nul_bytes' => $hasNul,
                'line_endings' => $lineEndings,
            ];
        } finally {
            fclose($src);
            fclose($dst);
        }
    }

    /**
     * Detect delimiter, Excel sep=<c> directive, and leading preamble rows.
     *
     * @param string $utf8Path
     * @param array  $opts
     * @return array
     */
    public function detectDialectAndPreamble(string $utf8Path, array $opts): array
    {
        $hasHeaderOverride = isset($opts['header_override']) && is_array($opts['header_override']) && count($opts['header_override']) > 0;
        $fh = @fopen($utf8Path, 'rb');
        if ($fh === false) {
            return [
                'delimiter' => ($opts['delimiter'] !== 'auto') ? $opts['delimiter'] : ',',
                'detected_delimiter' => ',',
                'sep_directive' => null,
                'detected_skip_rows' => 0,
                'skip_rows' => ($opts['skip_rows'] !== null) ? (int) $opts['skip_rows'] : 0,
            ];
        }

        $rawLines = [];
        $nonEmptyCount = 0;
        try {
            while (!feof($fh) && count($rawLines) < 80 && $nonEmptyCount < 45) {
                $line = fgets($fh);
                if ($line === false) {
                    break;
                }
                $clean = rtrim($line, "\r\n");
                $rawLines[] = $clean;
                if (trim($clean) !== '') {
                    $nonEmptyCount++;
                }
            }
        } finally {
            fclose($fh);
        }

        $sepDirective = null;
        $startIdx = 0;
        if (count($rawLines) > 0 && preg_match('/^\s*sep\s*=\s*(,|;|\||\t|\\\\t)\s*$/i', $rawLines[0], $m) === 1) {
            $sepDirective = (strtolower($m[1]) === '\\t') ? "\t" : $m[1];
            $startIdx = 1;
        }

        if ($hasHeaderOverride) {
            $detectedDelimiter = ',';
        } elseif ($sepDirective !== null) {
            $detectedDelimiter = $sepDirective;
        } else {
            $contentLines = [];
            for ($i = $startIdx; $i < count($rawLines) && count($contentLines) < 40; $i++) {
                $t = trim($rawLines[$i]);
                if ($t === '' || $t[0] === '#') {
                    continue;
                }
                $contentLines[] = $rawLines[$i];
            }
            $detectedDelimiter = $this->scoreDelimiters($contentLines);
        }

        $delimiter = ($opts['delimiter'] !== 'auto') ? $opts['delimiter'] : $detectedDelimiter;

        if ($hasHeaderOverride) {
            $detectedSkip = 0;
        } else {
            $detectedSkip = $this->detectPreambleSkipRows($rawLines, $startIdx, $delimiter);
        }

        $skipRows = ($opts['skip_rows'] !== null) ? (int) $opts['skip_rows'] : $detectedSkip;

        return [
            'delimiter' => $delimiter,
            'detected_delimiter' => $detectedDelimiter,
            'sep_directive' => $sepDirective,
            'detected_skip_rows' => $detectedSkip,
            'skip_rows' => $skipRows,
        ];
    }

    /**
     * Pure-PHP RFC 4180 quote-aware streaming record reader compatible with PHP 7.3+.
     * Supports doubled double-quote escapes ("") and multiline quoted fields bounded
     * to 64 lines and 2 MB per record.
     *
     * @param resource $fh
     * @param string   $delimiter
     * @param bool     $unclosed
     * @param int      $linesRead
     * @return array|null
     */
    public function readRfc4180Record($fh, string $delimiter, &$unclosed, &$linesRead): ?array
    {
        $unclosed = false;
        $linesRead = 0;

        $line = fgets($fh);
        if ($line === false) {
            return null;
        }
        $linesRead = 1;
        $line = rtrim($line, "\r\n");

        if (strpos($line, '"') === false) {
            return explode($delimiter, $line);
        }

        $fields = [];
        $buf = '';
        $inQuotes = false;
        $atFieldStart = true;
        $totalBytes = strlen($line);

        while (true) {
            $len = strlen($line);
            for ($i = 0; $i < $len; $i++) {
                $ch = $line[$i];
                if ($inQuotes) {
                    if ($ch === '"') {
                        if ($i + 1 < $len && $line[$i + 1] === '"') {
                            $buf .= '"';
                            $i++;
                        } else {
                            $inQuotes = false;
                        }
                    } else {
                        $buf .= $ch;
                    }
                } else {
                    if ($atFieldStart && $ch === '"') {
                        $inQuotes = true;
                        $atFieldStart = false;
                    } elseif ($ch === $delimiter) {
                        $fields[] = $buf;
                        $buf = '';
                        $atFieldStart = true;
                    } else {
                        $buf .= $ch;
                        $atFieldStart = false;
                    }
                }
            }

            if (!$inQuotes) {
                break;
            }

            if ($linesRead >= self::MAX_MULTILINE_LINES || $totalBytes >= self::MAX_MULTILINE_BYTES) {
                $unclosed = true;
                break;
            }

            $next = fgets($fh);
            if ($next === false) {
                $unclosed = true;
                break;
            }
            $linesRead++;
            $line = rtrim($next, "\r\n");
            $totalBytes += strlen($line) + 1;
            $buf .= "\n";
        }

        $fields[] = $buf;
        return $fields;
    }

    /**
     * Alias delegating to readRfc4180Record().
     *
     * @param resource $fh
     * @param string   $delimiter
     * @param bool     $unclosedFlag
     * @return array|null
     */
    public function readCsvRecord($fh, string $delimiter, &$unclosedFlag): ?array
    {
        $linesRead = 0;
        return $this->readRfc4180Record($fh, $delimiter, $unclosedFlag, $linesRead);
    }

    /**
     * Format a single record as an RFC 4180 comma-separated line terminated by LF.
     *
     * @param array $fields
     * @return string
     */
    public function formatCsvLine(array $fields): string
    {
        $out = [];
        foreach ($fields as $field) {
            $s = ($field === null) ? '' : (string) \PANDORA\Helpers\Helpers::neutralizeCsvCell((string) $field);
            if (strpbrk($s, ",\"\n\r") !== false) {
                $out[] = '"' . str_replace('"', '""', $s) . '"';
            } else {
                $out[] = $s;
            }
        }
        return implode(',', $out) . "\n";
    }

    /**
     * Strip invisible Unicode formatting characters, replace NBSP and embedded
     * control whitespace with spaces, and trim leading/trailing ASCII whitespace.
     *
     * @param string $v
     * @param bool   $changed
     * @return string
     */
    public function stripInvisibleAndTrim(string $v, &$changed = false): string
    {
        $out = $v;
        if (strpos($out, "\xC2\xA0") !== false) {
            $out = str_replace("\xC2\xA0", ' ', $out);
        }
        if (strpos($out, "\xE2") !== false || strpos($out, "\xEF") !== false) {
            $out = str_replace(
                ["\xE2\x80\x8B", "\xE2\x80\x8C", "\xE2\x80\x8D", "\xEF\xBB\xBF", "\xE2\x81\xA0"],
                '',
                $out
            );
        }
        if (strpbrk($out, "\r\n\t") !== false) {
            $out = str_replace(["\r\n", "\r", "\n", "\t"], ' ', $out);
        }
        $out = trim($out, " \t\n\r\0\x0B");
        $changed = ($out !== $v);
        return $out;
    }

    /**
     * Check whether a string is a canonical numeric literal.
     *
     * @param string $v
     * @return bool
     */
    public function isStandardNumber(string $v): bool
    {
        return preg_match('/^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/', $v) === 1;
    }

    /**
     * Parse a European decimal comma string into a canonical dot-decimal string.
     *
     * @param string $v
     * @param bool   $allowThreeDigitAmbiguous
     * @return string|null
     */
    public function parseEuropeanDecimal(string $v, bool $allowThreeDigitAmbiguous = true): ?string
    {
        if (strpos($v, ',') === false) {
            return null;
        }
        if (preg_match('/^[+-]?\d{1,3}(?:\.\d{3})+,\d+(?:[eE][+-]?\d+)?$/', $v) === 1) {
            return str_replace(',', '.', str_replace('.', '', $v));
        }
        if (preg_match('/^[+-]?\d+,\d+(?:[eE][+-]?\d+)?$/', $v) === 1) {
            if (!$allowThreeDigitAmbiguous && preg_match('/^[+-]?[1-9]\d{0,2},\d{3}$/', $v) === 1) {
                return null;
            }
            return str_replace(',', '.', $v);
        }
        return null;
    }

    /**
     * Parse a comma- or space-grouped thousands number into a canonical dot string.
     *
     * @param string $v
     * @return string|null
     */
    public function parseThousandsNumber(string $v): ?string
    {
        if (strpos($v, ',') !== false) {
            if (preg_match('/^[+-]?[1-9]\d{0,2}(?:,\d{3})+(?:\.\d+)?(?:[eE][+-]?\d+)?$/', $v) === 1) {
                return str_replace(',', '', $v);
            }
        }
        if (strpos($v, ' ') !== false) {
            if (preg_match('/^[+-]?[1-9]\d{0,2}(?: \d{3})+(?:\.\d+)?(?:[eE][+-]?\d+)?$/', $v) === 1) {
                return str_replace(' ', '', $v);
            }
        }
        return null;
    }

    /**
     * Parse left/right-censored quantitative readings or symbolic LOD tokens.
     *
     * @param string $v
     * @return array|null
     */
    public function parseCensoredValue(string $v): ?array
    {
        $low = $this->toLower($v);
        if (isset(self::SYMBOLIC_CENSORED_TOKENS[$low])) {
            return ['op' => 'text_censored', 'num' => null];
        }
        if (preg_match('/^(<=|<|>=|>)\s*([+-]?(?:\d+(?:[.,]\d+)?|\.\d+)(?:[eE][+-]?\d+)?)(?:\s*[a-zA-Z%\x{00B5}\x{03BC}\/\x{00B0}\x{00B2}\x{00B3}]+)?$/u', $v, $m) === 1) {
            $numStr = $m[2];
            if (strpos($numStr, ',') !== false && strpos($numStr, '.') === false) {
                $numStr = str_replace(',', '.', $numStr);
            } elseif (strpos($numStr, ',') !== false) {
                $numStr = str_replace(',', '', $numStr);
            }
            if (!is_numeric($numStr)) {
                return null;
            }
            return ['op' => $m[1], 'num' => (float) $numStr];
        }
        return null;
    }

    /**
     * Parse values carrying a common currency prefix or measurement unit suffix.
     *
     * @param string $v
     * @return array|null
     */
    public function parseUnitValue(string $v): ?array
    {
        $numPat = '[+-]?(?:\d{1,3}(?:[., ]\d{3})*(?:[.,]\d+)?|\d+(?:[.,]\d+)?|\.\d+)(?:[eE][+-]?\d+)?';
        if (preg_match('/^(\$|€|£)\s*(' . $numPat . ')$/u', $v, $m) === 1) {
            $rawNum = trim($m[2]);
            if ($this->extractCanonicalNumber($rawNum, true, true, false) !== null || $this->parseEuropeanDecimal($rawNum, true) !== null) {
                return ['unit' => $m[1], 'num_raw' => $rawNum, 'position' => 'prefix'];
            }
        }
        $unitsPat = 'cells\/(?:µ|μ|u)L|mmol\/L|mg\/L|pg\/mL|ng\/mL|(?:µ|μ|u)g\/mL|IU\/mL|U\/mL|g\/dL|min|hr|ms|kg|cm|dB|Hz|(?:µ|μ|u)M|mM|%|h|s';
        if (preg_match('/^(' . $numPat . ')\s*(' . $unitsPat . ')$/u', $v, $m) === 1) {
            $rawNum = trim($m[1]);
            $unit = str_replace('μ', 'µ', $m[2]);
            if ($this->extractCanonicalNumber($rawNum, true, true, false) !== null || $this->parseEuropeanDecimal($rawNum, true) !== null) {
                return ['unit' => $unit, 'num_raw' => $rawNum, 'position' => 'suffix'];
            }
        }
        return null;
    }

    /**
     * Detect strings resembling Excel date-mangled gene symbols (e.g. 1-Mar, 2-Sep).
     *
     * @param string $v
     * @return bool
     */
    public function isExcelDateMangledGene(string $v): bool
    {
        return preg_match('/^(?:\d{1,2}-(Mar|Sep|Sept|Dec|Oct|Feb|Nov|Apr|May|Jun|Jul|Jan)|(Mar|Sep|Sept|Dec|Oct)-\d{1,2})$/i', $v) === 1;
    }

    /**
     * Inspect a delimited file and produce full format diagnostics, missing token
     * breakdown, column diagnostics, readiness scores, ML recommendations, and preview sample.
     *
     * @param string $filePath
     * @param array  $options
     * @param int    $maxScanBytes
     * @param int    $maxScanRows
     * @return array
     */
    public function inspectFile(string $filePath, array $options = [], int $maxScanBytes = 4194304, int $maxScanRows = 5000): array
    {
        $opts = $this->normalizeOptions($options);
        $utf8Path = $this->createTempPath('csvdoc_inspect_');

        try {
            $encInfo = $this->normalizeEncodingToTempFile($filePath, $utf8Path);
            $dialect = $this->detectDialectAndPreamble($utf8Path, $opts);
            $delimiter = $dialect['delimiter'];
            $skipRows = $dialect['skip_rows'];

            $customNaSet = $this->buildLowerSet($opts['custom_na_tokens']);
            $selectedSentinels = $this->buildSentinelLookup($opts['sentinel_values']);

            $fh = @fopen($utf8Path, 'rb');
            if ($fh === false) {
                throw new \RuntimeException('Failed to open normalized temporary file.');
            }

            try {
                $physicalLine = 0;
                for ($s = 0; $s < $skipRows && !feof($fh); $s++) {
                    if (fgets($fh) === false) {
                        break;
                    }
                    $physicalLine++;
                }

                $unclosed = false;
                $linesRead = 0;
                $headerRecord = $this->readRfc4180Record($fh, $delimiter, $unclosed, $linesRead);
                $unclosedQuoteLine = $unclosed ? ($physicalLine + 1) : null;
                $headerPhysicalLine = $physicalLine + 1;
                $physicalLine += $linesRead;

                if ($headerRecord === null || (count($headerRecord) === 1 && $headerRecord[0] === '' && feof($fh))) {
                    return $this->buildEmptyFileReport($encInfo, $dialect);
                }

                if ($opts['header_override'] !== null) {
                    $rawHeaders = $opts['header_override'];
                    if (count($headerRecord) > count($rawHeaders)) {
                        for ($k = count($rawHeaders); $k < count($headerRecord); $k++) {
                            $rawHeaders[] = $headerRecord[$k];
                        }
                    }
                } else {
                    $rawHeaders = $headerRecord;
                }

                $colsTotal = count($rawHeaders);
                $trackReservoir = ($colsTotal <= 500);
                $reservoirCap = ($colsTotal <= 100) ? 500 : 150;
                $trackDetailUnique = ($colsTotal <= 500);

                $headerInfo = $this->planHeaders($rawHeaders, $opts['trim_whitespace'], $opts['fix_headers'], $opts['sanitize_header_chars']);

                // Pass 1 over scan window: collect column classification stats and raw sample
                $colStats = $this->initPass1Stats($colsTotal, true, $trackReservoir);
                $scannedRows = 0;
                $nonEmptyRows = 0;
                $emptyRows = 0;
                $raggedShortCount = 0;
                $raggedEmptyOverflowCount = 0;
                $raggedNonEmptyOverflowCount = 0;
                $raggedShortExamples = [];
                $raggedEmptyOverflowExamples = [];
                $raggedNonEmptyOverflowExamples = [];
                $whitespaceCellCount = 0;
                $whitespaceExamples = [];
                $isSampled = false;
                $bytesScanned = 0;
                $sampleRows = [];
                $rowStartOffset = ftell($fh);
                $startDataOffset = ($rowStartOffset !== false) ? $rowStartOffset : 0;

                // Track compositional row sums on first 200 rows if wide enough
                $compRowsChecked = 0;
                $compSumOne = 0;
                $compSumHundred = 0;

                $recUnclosed = false;
                $recLines = 0;
                while (($row = $this->readRfc4180Record($fh, $delimiter, $recUnclosed, $recLines)) !== null) {
                    $recStartLine = $physicalLine + 1;
                    $physicalLine += $recLines;
                    if ($recUnclosed && $unclosedQuoteLine === null) {
                        $unclosedQuoteLine = $recStartLine;
                    }

                    $scannedRows++;
                    if (count($sampleRows) < 50) {
                        $sampleRows[] = array_slice($row, 0, 40);
                    }

                    if ($this->isEmptyRow($row)) {
                        $emptyRows++;
                    } else {
                        $nonEmptyRows++;
                        $rLen = count($row);
                        if ($rLen < $colsTotal) {
                            $raggedShortCount++;
                            if (count($raggedShortExamples) < 5) {
                                $raggedShortExamples[] = 'Line ' . $recStartLine . ': ' . $rLen . ' of ' . $colsTotal . ' columns';
                            }
                        } elseif ($rLen > $colsTotal) {
                            $hasNonEmptyExtra = false;
                            for ($e = $colsTotal; $e < $rLen; $e++) {
                                if (trim($row[$e]) !== '') {
                                    $hasNonEmptyExtra = true;
                                    break;
                                }
                            }
                            if ($hasNonEmptyExtra) {
                                $raggedNonEmptyOverflowCount++;
                                if (count($raggedNonEmptyOverflowExamples) < 5) {
                                    $raggedNonEmptyOverflowExamples[] = 'Line ' . $recStartLine . ': ' . $rLen . ' columns (' . ($rLen - $colsTotal) . ' non-empty extra)';
                                }
                            } else {
                                $raggedEmptyOverflowCount++;
                                if (count($raggedEmptyOverflowExamples) < 5) {
                                    $raggedEmptyOverflowExamples[] = 'Line ' . $recStartLine . ': ' . ($rLen - $colsTotal) . ' empty trailing cell(s)';
                                }
                            }
                        }

                        $rowSumPos = 0.0;
                        $rowPosCount = 0;
                        $rowHasNeg = false;
                        $checkComp = ($compRowsChecked < 200 && $colsTotal >= 5 && $colsTotal <= 500);

                        $limit = min($rLen, $colsTotal);
                        for ($c = 0; $c < $limit; $c++) {
                            $rawVal = $row[$c];
                            $wsChanged = false;
                            $trimmed = $this->stripInvisibleAndTrim($rawVal, $wsChanged);
                            if ($wsChanged) {
                                $whitespaceCellCount++;
                                if (count($whitespaceExamples) < 5) {
                                    $whitespaceExamples[] = 'Row ' . $scannedRows . ' · ' . $this->displayHeader($headerInfo['raw'][$c], $c) . ': "' . $this->truncatePreview($rawVal) . '"';
                                }
                            }
                            $this->accumulatePass1Cell(
                                $colStats[$c],
                                $trimmed,
                                $customNaSet,
                                true,
                                $trackReservoir,
                                $reservoirCap
                            );

                            if ($checkComp && $c > 0 && $trimmed !== '') {
                                $cv = $trimmed;
                                if (substr($cv, -1) === '%') {
                                    $cv = trim(substr($cv, 0, -1));
                                }
                                if ($this->isStandardNumber($cv)) {
                                    $fv = (float) $cv;
                                    if ($fv < 0) {
                                        $rowHasNeg = true;
                                    } else {
                                        $rowSumPos += $fv;
                                        $rowPosCount++;
                                    }
                                }
                            }
                        }

                        if ($checkComp && !$rowHasNeg && $rowPosCount >= 5) {
                            $compRowsChecked++;
                            if ($rowSumPos >= 0.95 && $rowSumPos <= 1.05) {
                                $compSumOne++;
                            } elseif ($rowSumPos >= 95.0 && $rowSumPos <= 105.0) {
                                $compSumHundred++;
                            }
                        }
                    }

                    $curPos = ftell($fh);
                    $bytesScanned = ($curPos !== false) ? ($curPos - $startDataOffset) : $bytesScanned;
                    if ($scannedRows >= $maxScanRows || $bytesScanned >= $maxScanBytes) {
                        if (!feof($fh)) {
                            $isSampled = true;
                        }
                        break;
                    }
                }

                $rowsTotal = $scannedRows;
                if ($isSampled) {
                    $extraLines = 0;
                    $lastByte = '';
                    while (!feof($fh)) {
                        $chunk = fread($fh, 1048576);
                        if ($chunk === false || $chunk === '') {
                            continue;
                        }
                        $extraLines += substr_count($chunk, "\n");
                        $lastByte = $chunk[strlen($chunk) - 1];
                    }
                    if ($lastByte !== '') {
                        $rowsTotal += ($lastByte === "\n") ? $extraLines : ($extraLines + 1);
                    }
                }

                // Finalize column profiles from Pass 1
                $profiles = $this->finalizePass1Profiles($colStats, $headerInfo, $delimiter, $nonEmptyRows, $opts);

                // Detect suspected sentinels per numeric column
                $sentinelAgg = [];
                for ($c = 0; $c < $colsTotal; $c++) {
                    if (!$profiles[$c]['is_numeric'] || empty($colStats[$c]['sentinel_hits'])) {
                        continue;
                    }
                    $colLabel = $this->displayHeader($headerInfo['cleaned'][$c], $c);
                    foreach ($colStats[$c]['sentinel_hits'] as $cand => $hitCount) {
                        $candStr = (string) $cand;
                        $reason = $this->evaluateSentinelCandidate((float) $candStr, $colStats[$c]['reservoir']);
                        if ($reason !== null) {
                            $profiles[$c]['sentinels'][] = $candStr;
                            if (!isset($sentinelAgg[$candStr])) {
                                $sentinelAgg[$candStr] = [
                                    'value' => $candStr,
                                    'count' => 0,
                                    'columns' => [],
                                    'reason' => $reason,
                                ];
                            }
                            $sentinelAgg[$candStr]['count'] += $hitCount;
                            if (count($sentinelAgg[$candStr]['columns']) < 10) {
                                $sentinelAgg[$candStr]['columns'][] = $colLabel;
                            }
                        }
                    }
                }

                // Pass 2 over the same scan window: exact token breakdown, examples,
                // post-transform constancy/NA/distribution stats, duplicates, date-mangled genes, ID dupes
                $missingTokenMap = [];
                $infCount = 0;
                $infCols = [];
                $infExamples = [];
                $euCount = 0;
                $euCols = [];
                $euExamples = [];
                $thouCount = 0;
                $thouCols = [];
                $thouExamples = [];
                $unitCount = 0;
                $unitCols = [];
                $unitExamples = [];
                $censoredCount = 0;
                $censoredCols = [];
                $censoredExamples = [];
                $mixedCount = 0;
                $mixedCols = [];
                $mixedExamples = [];
                $naStdCount = 0;
                $naStdCols = [];
                $naStdExamples = [];
                $boolCols = [];
                $boolCellCount = 0;
                $boolExamples = [];
                $labelCols = [];
                $labelCellCount = 0;
                $labelExamples = [];
                $excelGeneExamples = [];
                $excelGeneCols = [];
                $excelGeneCount = 0;

                // Header checks for Excel date-mangled gene symbols
                for ($c = 0; $c < $colsTotal; $c++) {
                    $ht = $headerInfo['trimmed'][$c];
                    if ($ht !== '' && $this->isExcelDateMangledGene($ht)) {
                        $excelGeneCount++;
                        $this->addUniqueCapped($excelGeneCols, $ht, 10);
                        if (count($excelGeneExamples) < 5) {
                            $excelGeneExamples[] = 'Header col ' . ($c + 1) . ': "' . $ht . '"';
                        }
                    }
                }
                $col0IsDateLike = ($colsTotal > 0 && preg_match('/\b(date|time|day|month|year|dob|visit|timestamp)\b/i', $headerInfo['trimmed'][0]) === 1);
                $col0IsIdLike = ($colsTotal > 0 && $this->isIdLikeHeader($headerInfo['trimmed'][0]));
                $col0Seen = [];
                $col0DupCount = 0;
                $col0DupExamples = [];

                $numStats = [];
                $colNaBefore = array_fill(0, $colsTotal, 0);
                $colNaAfter = array_fill(0, $colsTotal, 0);
                $colFirstValAfter = array_fill(0, $colsTotal, null);
                $colHasSecondAfter = array_fill(0, $colsTotal, false);
                $colUniqueSets = $trackDetailUnique ? array_fill(0, $colsTotal, []) : null;
                $colUniqueOverflow = array_fill(0, $colsTotal, false);
                $colFreqSmall = [];
                $colFreqOverflow = array_fill(0, $colsTotal, false);

                for ($c = 0; $c < $colsTotal; $c++) {
                    $numStats[$c] = [
                        'n' => 0,
                        'mean' => 0.0,
                        'm2' => 0.0,
                        'm3' => 0.0,
                        'min' => null,
                        'max' => null,
                        'zeros' => 0,
                    ];
                    $colFreqSmall[$c] = [];
                }

                $dupHashes = [];
                $duplicateRows = 0;
                $duplicateExamples = [];

                fseek($fh, $startDataOffset);
                $rowIdx = 0;
                $keptRowCount = 0;

                while ($rowIdx < $scannedRows && ($row = $this->readRfc4180Record($fh, $delimiter, $recUnclosed, $recLines)) !== null) {
                    $rowIdx++;
                    $isEmpty = $this->isEmptyRow($row);
                    if ($isEmpty && $opts['drop_empty_rows']) {
                        continue;
                    }
                    $keptRowCount++;
                    $rLen = count($row);
                    $hashParts = [];

                    for ($c = 0; $c < $colsTotal; $c++) {
                        $rawCell = ($c < $rLen) ? $row[$c] : '';
                        $wasMissingSlot = ($c >= $rLen);
                        $wsChanged = false;
                        $trimmed = $this->stripInvisibleAndTrim($rawCell, $wsChanged);
                        $colName = $this->displayHeader($headerInfo['cleaned'][$c], $c);
                        $prof = $profiles[$c];

                        if ($c === 0 && !$col0IsDateLike && $trimmed !== '' && $this->isExcelDateMangledGene($trimmed)) {
                            $excelGeneCount++;
                            $this->addUniqueCapped($excelGeneCols, $colName, 10);
                            if (count($excelGeneExamples) < 5) {
                                $excelGeneExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '"';
                            }
                        }
                        if ($c === 0 && $col0IsIdLike && $trimmed !== '' && !$this->isUnambiguousMissing($trimmed, $customNaSet)) {
                            if (isset($col0Seen[$trimmed])) {
                                $col0DupCount++;
                                if (count($col0DupExamples) < 5) {
                                    $col0DupExamples[] = 'Row ' . $rowIdx . ': "' . $this->truncatePreview($trimmed) . '"';
                                }
                            } elseif (count($col0Seen) < 50000) {
                                $col0Seen[$trimmed] = true;
                            }
                        }

                        if ($trimmed === '' || $trimmed === 'NA') {
                            $colNaBefore[$c]++;
                        }

                        $cellEvent = null;
                        $outVal = $this->transformCell(
                            $rawCell,
                            $wasMissingSlot,
                            $prof,
                            $opts,
                            $customNaSet,
                            $selectedSentinels,
                            $cellEvent,
                            true
                        );

                        if ($cellEvent !== null) {
                            $kind = $cellEvent['kind'];
                            if ($kind === 'na_unambiguous' || $kind === 'na_numeric_only' || $kind === 'na_custom') {
                                $cat = ($kind === 'na_unambiguous') ? 'unambiguous' : (($kind === 'na_numeric_only') ? 'numeric_only' : 'custom');
                                $tokKey = $cat . "\0" . $trimmed;
                                if (!isset($missingTokenMap[$tokKey])) {
                                    $missingTokenMap[$tokKey] = [
                                        'token' => $trimmed,
                                        'count' => 0,
                                        'category' => $cat,
                                        'columns' => [],
                                        'will_convert' => $opts['standardize_na'],
                                    ];
                                }
                                $missingTokenMap[$tokKey]['count']++;
                                $this->addUniqueCapped($missingTokenMap[$tokKey]['columns'], $colName, 8);
                                $naStdCount++;
                                $this->addUniqueCapped($naStdCols, $colName, 10);
                                if (count($naStdExamples) < 5) {
                                    $naStdExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $this->truncatePreview($trimmed) . '" -> NA';
                                }
                            } elseif ($kind === 'infinity') {
                                $tokKey = "infinity\0" . $trimmed;
                                if (!isset($missingTokenMap[$tokKey])) {
                                    $missingTokenMap[$tokKey] = [
                                        'token' => $trimmed,
                                        'count' => 0,
                                        'category' => 'infinity',
                                        'columns' => [],
                                        'will_convert' => $opts['convert_inf'],
                                    ];
                                }
                                $missingTokenMap[$tokKey]['count']++;
                                $this->addUniqueCapped($missingTokenMap[$tokKey]['columns'], $colName, 8);
                                $infCount++;
                                $this->addUniqueCapped($infCols, $colName, 10);
                                if (count($infExamples) < 5) {
                                    $infExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $this->truncatePreview($trimmed) . '" -> NA';
                                }
                            } elseif ($kind === 'decimal_comma') {
                                $euCount++;
                                $this->addUniqueCapped($euCols, $colName, 10);
                                if (count($euExamples) < 5) {
                                    $euExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '" -> ' . $cellEvent['suggested'];
                                }
                            } elseif ($kind === 'thousands') {
                                $thouCount++;
                                $this->addUniqueCapped($thouCols, $colName, 10);
                                if (count($thouExamples) < 5) {
                                    $thouExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '" -> ' . $cellEvent['suggested'];
                                }
                            } elseif ($kind === 'unit') {
                                $unitCount++;
                                $this->addUniqueCapped($unitCols, $colName, 10);
                                if (count($unitExamples) < 5) {
                                    $unitExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '" -> ' . $cellEvent['suggested'];
                                }
                            } elseif ($kind === 'censored') {
                                $censoredCount++;
                                $this->addUniqueCapped($censoredCols, $colName, 10);
                                if (count($censoredExamples) < 5) {
                                    $censoredExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '"';
                                }
                            } elseif ($kind === 'mixed_typo') {
                                $mixedCount++;
                                $this->addUniqueCapped($mixedCols, $colName, 10);
                                if (count($mixedExamples) < 5) {
                                    $mixedExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $this->truncatePreview($trimmed) . '" -> NA';
                                }
                            } elseif ($kind === 'label_variant') {
                                $labelCellCount++;
                                $this->addUniqueCapped($labelCols, $colName, 10);
                                if (count($labelExamples) < 5) {
                                    $labelExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '" -> "' . $cellEvent['suggested'] . '"';
                                }
                            } elseif ($kind === 'boolean_variant') {
                                $boolCellCount++;
                                $this->addUniqueCapped($boolCols, $colName, 10);
                                if (count($boolExamples) < 5) {
                                    $boolExamples[] = 'Row ' . $rowIdx . ' · ' . $colName . ': "' . $trimmed . '" -> "' . $cellEvent['suggested'] . '"';
                                }
                            }
                        }

                        $outTrim = trim($outVal);
                        $isOutNa = ($outTrim === '' || $outTrim === 'NA');
                        if ($isOutNa) {
                            $colNaAfter[$c]++;
                        } else {
                            if ($colFirstValAfter[$c] === null) {
                                $colFirstValAfter[$c] = $outTrim;
                            } elseif (!$colHasSecondAfter[$c] && $colFirstValAfter[$c] !== $outTrim) {
                                $colHasSecondAfter[$c] = true;
                            }

                            if ($trackDetailUnique && !$colUniqueOverflow[$c]) {
                                $colUniqueSets[$c][$outTrim] = true;
                                if (count($colUniqueSets[$c]) > 1000) {
                                    $colUniqueOverflow[$c] = true;
                                }
                            }

                            if (!$colFreqOverflow[$c]) {
                                if (!isset($colFreqSmall[$c][$outTrim])) {
                                    if (count($colFreqSmall[$c]) < 25) {
                                        $colFreqSmall[$c][$outTrim] = 1;
                                    } else {
                                        $colFreqOverflow[$c] = true;
                                        $colFreqSmall[$c] = [];
                                    }
                                } else {
                                    $colFreqSmall[$c][$outTrim]++;
                                }
                            }

                            if ($this->isStandardNumber($outTrim)) {
                                $this->updateOnlineMoments($numStats[$c], (float) $outTrim);
                            }
                        }

                        if ($c < 500) {
                            $hashParts[] = $outVal;
                        }
                    }

                    $rowHash = hash('sha256', implode("\x1F", $hashParts), true);
                    if (isset($dupHashes[$rowHash])) {
                        $duplicateRows++;
                        if (count($duplicateExamples) < 5) {
                            $duplicateExamples[] = 'Row ' . $rowIdx . ' duplicates row ' . $dupHashes[$rowHash];
                        }
                    } elseif (count($dupHashes) < 50000) {
                        $dupHashes[$rowHash] = $rowIdx;
                    }
                }
            } finally {
                fclose($fh);
            }

            // Classify dropped columns and build per-column diagnostic objects
            $emptyColNames = [];
            $highNa50Names = [];
            $highNaActiveNames = [];
            $constantColNames = [];
            $rescuedNumericCount = 0;
            $columnDiagnostics = [];
            $remainingCols = 0;
            $numericColIndices = [];

            for ($c = 0; $c < $colsTotal; $c++) {
                $prof = $profiles[$c];
                $rawName = $headerInfo['raw'][$c];
                $cleanName = $headerInfo['cleaned'][$c];
                $colLabel = $this->displayHeader($cleanName, $c);
                $isEmptyCol = ($keptRowCount > 0 && $prof['non_empty_count'] === 0);
                $naPctBefore = ($keptRowCount > 0) ? round(($colNaBefore[$c] / $keptRowCount) * 100.0, 2) : 0.0;
                $naPctAfter = ($keptRowCount > 0) ? round(($colNaAfter[$c] / $keptRowCount) * 100.0, 2) : 0.0;
                $isHighNa50 = (!$isEmptyCol && $keptRowCount > 0 && $naPctAfter > 50.0);
                $isHighNaActive = (!$isEmptyCol && $opts['drop_high_na_threshold'] > 0 && $keptRowCount > 0 && $naPctAfter > $opts['drop_high_na_threshold']);
                $isConstant = (!$isEmptyCol && $keptRowCount >= 2 && $colFirstValAfter[$c] !== null && !$colHasSecondAfter[$c]);

                if ($isEmptyCol) {
                    $emptyColNames[] = $colLabel;
                }
                if ($isHighNa50) {
                    $highNa50Names[] = $colLabel;
                }
                if ($isHighNaActive) {
                    $highNaActiveNames[] = $colLabel;
                }
                if ($isConstant) {
                    $constantColNames[] = $colLabel;
                }

                $droppedReason = null;
                if ($isEmptyCol && $opts['drop_empty_cols']) {
                    $droppedReason = 'empty';
                } elseif ($isHighNaActive) {
                    $droppedReason = 'high_na';
                } elseif ($isConstant && $opts['drop_constant_cols']) {
                    $droppedReason = 'constant';
                } else {
                    $remainingCols++;
                }

                $rawType = $this->inferRawType($prof, $keptRowCount);
                $cleanedType = $this->inferCleanedType($prof, $opts, $keptRowCount, $colNaAfter[$c]);
                $rescuedNumeric = ($rawType !== 'numeric' && $cleanedType === 'numeric');
                if ($rescuedNumeric) {
                    $rescuedNumericCount++;
                }
                if ($cleanedType === 'numeric' && $droppedReason === null) {
                    $numericColIndices[] = $c;
                }

                if ($c < self::MAX_COLUMN_DIAGNOSTICS) {
                    $colIssues = [];
                    if ($isEmptyCol) {
                        $colIssues[] = 'empty_col';
                    }
                    if ($isConstant) {
                        $colIssues[] = 'constant_col';
                    }
                    if ($isHighNa50) {
                        $colIssues[] = 'high_na';
                    }
                    if ($prof['na_token_hits'] > 0) {
                        $colIssues[] = 'disguised_na';
                    }
                    if ($prof['inf_hits'] > 0) {
                        $colIssues[] = 'infinity';
                    }
                    if ($prof['is_eu_decimal']) {
                        $colIssues[] = 'decimal_comma';
                    }
                    if ($prof['has_thousands']) {
                        $colIssues[] = 'thousands';
                    }
                    if ($prof['dominant_unit'] !== null) {
                        $colIssues[] = 'units';
                    }
                    if ($prof['censored_hits'] > 0) {
                        $colIssues[] = 'censored';
                    }
                    if ($prof['mixed_hits'] > 0) {
                        $colIssues[] = 'mixed_numeric';
                    }
                    if (!empty($prof['sentinels'])) {
                        $colIssues[] = 'sentinel';
                    }
                    if (!empty($prof['label_merge_map'])) {
                        $colIssues[] = 'label_variants';
                    }
                    if ($prof['is_mixed_boolean']) {
                        $colIssues[] = 'mixed_booleans';
                    }
                    if ($this->isExcelDateMangledGene($headerInfo['trimmed'][$c])) {
                        $colIssues[] = 'excel_date_gene';
                    }

                    $ns = $numStats[$c];
                    $sd = null;
                    $skew = null;
                    if ($cleanedType === 'numeric' && $ns['n'] >= 2) {
                        $var = $ns['m2'] / ($ns['n'] - 1);
                        $sd = round(sqrt(max(0.0, $var)), 6);
                        if ($ns['n'] >= 3 && $ns['m2'] > 0.0) {
                            $m2Pop = $ns['m2'] / $ns['n'];
                            $m3Pop = $ns['m3'] / $ns['n'];
                            $denom = pow($m2Pop, 1.5);
                            if ($denom > 0.0) {
                                $skew = round($m3Pop / $denom, 4);
                            }
                        }
                    }

                    $uniqCount = 0;
                    if ($trackDetailUnique) {
                        $uniqCount = count($colUniqueSets[$c]);
                    } else {
                        $uniqCount = ($colFirstValAfter[$c] === null) ? 0 : ($colHasSecondAfter[$c] ? 2 : 1);
                    }

                    $columnDiagnostics[] = [
                        'index' => $c,
                        'original_name' => $rawName,
                        'cleaned_name' => $cleanName,
                        'raw_type' => $rawType,
                        'cleaned_type' => $cleanedType,
                        'rescued_numeric' => $rescuedNumeric,
                        'na_before' => $colNaBefore[$c],
                        'na_after' => $colNaAfter[$c],
                        'na_pct_before' => $naPctBefore,
                        'na_pct_after' => $naPctAfter,
                        'unique_count' => $uniqCount,
                        'skewness' => $skew,
                        'min' => ($cleanedType === 'numeric' && $ns['min'] !== null) ? round($ns['min'], 6) : null,
                        'max' => ($cleanedType === 'numeric' && $ns['max'] !== null) ? round($ns['max'], 6) : null,
                        'sd' => $sd,
                        'issues' => $colIssues,
                        'extracted_unit' => $prof['dominant_unit'],
                        'label_merge_map' => $prof['label_merge_map'],
                        'sentinels' => $prof['sentinels'],
                        'dropped_reason' => $droppedReason,
                    ];
                }
            }

            // Detect suspected transposed matrix
            $isSuspectedTransposed = $this->detectSuspectedTransposed($headerInfo['trimmed'], $profiles, $rowsTotal, $colsTotal);

            // Build categorized issues and compute readiness scores
            $blocking = [];
            $safeFixes = [];
            $optionalFixes = [];
            $advisories = [];
            $deductBefore = 0;
            $deductAfter = 0;

            if ($unclosedQuoteLine !== null) {
                $blocking[] = $this->makeIssue(
                    'unclosed_quote',
                    null,
                    'error',
                    'Unclosed double quote detected near line ' . $unclosedQuoteLine,
                    'An unmatched quotation mark causes CSV parsers to merge dozens of rows into a single broken cell.',
                    'Repair the stray quote mark in the source file or choose the correct delimiter above.',
                    1,
                    [],
                    ['Line ' . $unclosedQuoteLine]
                );
                $deductBefore += 45;
                $deductAfter += 45;
            }

            if ($colsTotal < 3) {
                $blocking[] = $this->makeIssue(
                    'too_few_columns',
                    'delimiter',
                    'error',
                    'Only ' . $colsTotal . ' column' . ($colsTotal === 1 ? '' : 's') . ' detected (minimum 3 required)',
                    'PANDORA requires at least 3 delimited columns (for example, sample ID, group/outcome, and features).',
                    'Try changing the delimiter or skipping leading title/comment rows above.',
                    $colsTotal,
                    array_slice($headerInfo['cleaned'], 0, 3),
                    []
                );
                $deductBefore += 45;
                $deductAfter += 45;
            }

            if ($nonEmptyRows < 2) {
                $blocking[] = $this->makeIssue(
                    'too_few_rows',
                    'skip_rows',
                    'error',
                    'Only ' . $nonEmptyRows . ' data row' . ($nonEmptyRows === 1 ? '' : 's') . ' detected (minimum 2 required)',
                    'At least 2 non-empty data rows are needed for profiling, visualization, and machine learning.',
                    'Verify that "Skip top rows" is not skipping past the table body.',
                    $nonEmptyRows,
                    [],
                    []
                );
                $deductBefore += 45;
                $deductAfter += 45;
            }

            $effectiveOutCols = $opts['transpose'] ? ($keptRowCount + 1) : $remainingCols;
            $effectiveOutRows = $opts['transpose'] ? max(0, $remainingCols - 1) : ($opts['deduplicate_rows'] ? max(0, $keptRowCount - $duplicateRows) : $keptRowCount);
            if ($colsTotal >= 3 && $effectiveOutCols < 3) {
                $blocking[] = $this->makeIssue(
                    'too_few_columns_after_clean',
                    'drop_high_na_threshold',
                    'error',
                    'Current cleanup options leave only ' . $effectiveOutCols . ' column' . ($effectiveOutCols === 1 ? '' : 's'),
                    'PANDORA requires at least 3 columns to store the cleaned CSV in Workspace.',
                    'Relax column-dropping filters (high-missingness threshold or constant columns) before saving.',
                    $effectiveOutCols,
                    [],
                    []
                );
                $deductAfter += 45;
            }
            if ($nonEmptyRows >= 2 && $effectiveOutRows < 2) {
                $blocking[] = $this->makeIssue(
                    'too_few_rows_after_clean',
                    'deduplicate_rows',
                    'error',
                    'Current cleanup options leave only ' . $effectiveOutRows . ' data row' . ($effectiveOutRows === 1 ? '' : 's'),
                    'At least 2 data rows must remain after row cleanup.',
                    'Disable duplicate row removal or adjust skipped preamble rows.',
                    $effectiveOutRows,
                    [],
                    []
                );
                $deductAfter += 45;
            }

            // Safe fixes
            if ($encInfo['encoding'] !== 'UTF-8' || $encInfo['has_bom'] || $encInfo['has_nul_bytes'] || $encInfo['line_endings'] !== 'LF') {
                $parts = [];
                $weight = 0;
                if ($encInfo['encoding'] !== 'UTF-8') {
                    $parts[] = $encInfo['encoding'] . ' encoding';
                    $weight += 12;
                }
                if ($encInfo['has_bom']) {
                    $parts[] = 'BOM byte prefix';
                    $weight += 6;
                }
                if ($encInfo['has_nul_bytes']) {
                    $parts[] = 'embedded NUL bytes';
                    $weight += 14;
                }
                if ($encInfo['line_endings'] !== 'LF') {
                    $parts[] = $encInfo['line_endings'] . ' line endings';
                    $weight += ($encInfo['line_endings'] === 'CR' || $encInfo['line_endings'] === 'mixed') ? 10 : 4;
                }
                $safeFixes[] = $this->makeIssue(
                    'encoding_normalization',
                    null,
                    'warning',
                    'Normalize file encoding & line endings (' . implode(', ', $parts) . ')',
                    'Legacy encodings, byte-order marks, NUL bytes, and CR-only line breaks corrupt column names or truncate row counts.',
                    'Automatically re-encoded to clean UTF-8 without BOM and standard LF newlines.',
                    count($parts),
                    [],
                    $parts
                );
                $deductBefore += min(18, $weight);
            }

            if ($delimiter !== ',' && $colsTotal >= 3) {
                $delimLabel = $this->describeDelimiter($delimiter);
                $safeFixes[] = $this->makeIssue(
                    'convert_delimiter',
                    'delimiter',
                    'warning',
                    'Convert ' . $delimLabel . ' delimiter to standard comma (,)',
                    'PANDORA stores Workspace CSV datasets as comma-delimited RFC 4180 files; other separators fail standard upload checks.',
                    'Convert all rows from ' . $delimLabel . ' separation to quoted comma-separated CSV.',
                    $rowsTotal + 1,
                    [],
                    ['Detected ' . $colsTotal . ' columns using ' . $delimLabel]
                );
                $deductBefore += 24;
            }

            if ($dialect['sep_directive'] !== null || $skipRows > 0) {
                $label = ($dialect['sep_directive'] !== null)
                    ? 'Skip Excel sep=' . $dialect['sep_directive'] . ' directive and preamble (' . $skipRows . ' row' . ($skipRows === 1 ? '' : 's') . ')'
                    : 'Skip ' . $skipRows . ' leading metadata/blank row' . ($skipRows === 1 ? '' : 's');
                $safeFixes[] = $this->makeIssue(
                    'skip_preamble',
                    'skip_rows',
                    'warning',
                    $label,
                    'Metadata lines or Excel separator hints above the real header shift column names and break tabular ingestion.',
                    'Start reading headers at line ' . $headerPhysicalLine . '.',
                    max(1, $skipRows),
                    [],
                    ['Header detected on physical line ' . $headerPhysicalLine]
                );
                $deductBefore += 15;
            }

            if ($headerInfo['issue_count'] > 0) {
                $safeFixes[] = $this->makeIssue(
                    'fix_headers',
                    'fix_headers',
                    'warning',
                    'Repair ' . $headerInfo['issue_count'] . ' blank, duplicate, or multiline column header' . ($headerInfo['issue_count'] === 1 ? '' : 's'),
                    'Blank, repeated, or multiline header names cause ambiguous feature selectors and duplicate mapping collisions.',
                    'Fill empty names (Column_N), collapse whitespace/newlines, and disambiguate duplicates with _2, _3.',
                    $headerInfo['issue_count'],
                    array_slice($headerInfo['issue_columns'], 0, 10),
                    array_slice($headerInfo['examples'], 0, 5)
                );
                $deductBefore += 8;
                if (!$opts['fix_headers']) {
                    $deductAfter += 8;
                }
            }

            if ($naStdCount > 0) {
                $safeFixes[] = $this->makeIssue(
                    'standardize_na',
                    'standardize_na',
                    'warning',
                    'Standardize ' . $naStdCount . ' disguised missing-value token' . ($naStdCount === 1 ? '' : 's') . ' to NA',
                    'Strings like NaaN, N/A, None, missing, Excel error codes, or numeric-column placeholders force numeric columns into text.',
                    'Convert recognized missing tokens to canonical NA (context-aware tokens are converted only in numeric columns).',
                    $naStdCount,
                    $naStdCols,
                    $naStdExamples
                );
                $deductBefore += 12;
                if (!$opts['standardize_na']) {
                    $deductAfter += 12;
                }
            }

            if ($infCount > 0) {
                $safeFixes[] = $this->makeIssue(
                    'convert_inf',
                    'convert_inf',
                    'warning',
                    'Convert ' . $infCount . ' infinite value' . ($infCount === 1 ? '' : 's') . ' (Inf / -Inf) to NA',
                    'Infinite readings typically arise from division by zero and crash scaling, PCA, and model training in R.',
                    'Replace Infinity / Inf / -Inf markers with NA.',
                    $infCount,
                    $infCols,
                    $infExamples
                );
                $deductBefore += 10;
                if (!$opts['convert_inf']) {
                    $deductAfter += 10;
                }
            }

            if ($euCount > 0) {
                $safeFixes[] = $this->makeIssue(
                    'fix_decimal_comma',
                    'fix_decimal_comma',
                    'warning',
                    'Convert ' . $euCount . ' European decimal comma' . ($euCount === 1 ? '' : 's') . ' to dot notation',
                    'Values formatted as 3,14 or 1.234,56 are parsed as categorical strings instead of numbers in standard R/CSV pipelines.',
                    'Rewrite localized decimal commas to dot-decimal floats.',
                    $euCount,
                    $euCols,
                    $euExamples
                );
                $deductBefore += 16;
                if (!$opts['fix_decimal_comma']) {
                    $deductAfter += 16;
                }
            }

            if ($thouCount > 0) {
                $safeFixes[] = $this->makeIssue(
                    'strip_thousands',
                    'strip_thousands',
                    'warning',
                    'Remove thousands separators from ' . $thouCount . ' numeric cell' . ($thouCount === 1 ? '' : 's'),
                    'Formatted numbers like "1,234.56" or "12 345" prevent automatic numeric parsing.',
                    'Strip comma and space grouping characters inside numeric columns.',
                    $thouCount,
                    $thouCols,
                    $thouExamples
                );
                $deductBefore += 10;
                if (!$opts['strip_thousands']) {
                    $deductAfter += 10;
                }
            }

            if ($whitespaceCellCount > 0) {
                $safeFixes[] = $this->makeIssue(
                    'trim_whitespace',
                    'trim_whitespace',
                    'info',
                    'Trim padding whitespace & invisible characters in ' . $whitespaceCellCount . ' cell' . ($whitespaceCellCount === 1 ? '' : 's'),
                    'Leading/trailing spaces, non-breaking spaces, zero-width characters, or embedded tabs split identical categories apart.',
                    'Normalize internal line breaks/tabs/NBSP, strip zero-width chars, and trim outer spaces.',
                    $whitespaceCellCount,
                    [],
                    $whitespaceExamples
                );
                $deductBefore += 5;
                if (!$opts['trim_whitespace']) {
                    $deductAfter += 5;
                }
            }

            if ($emptyRows > 0) {
                $safeFixes[] = $this->makeIssue(
                    'drop_empty_rows',
                    'drop_empty_rows',
                    'info',
                    'Remove ' . $emptyRows . ' completely empty row' . ($emptyRows === 1 ? '' : 's'),
                    'Blank rows exported from spreadsheets inflate sample counts and add all-NA observations.',
                    'Drop rows where every cell is empty or whitespace.',
                    $emptyRows,
                    [],
                    []
                );
                $deductBefore += 5;
                if (!$opts['drop_empty_rows']) {
                    $deductAfter += 5;
                }
            }

            if (count($emptyColNames) > 0) {
                $safeFixes[] = $this->makeIssue(
                    'drop_empty_cols',
                    'drop_empty_cols',
                    'info',
                    'Remove ' . count($emptyColNames) . ' completely empty column' . (count($emptyColNames) === 1 ? '' : 's'),
                    'Trailing empty Excel columns carry no signal and trigger zero-variance warnings downstream.',
                    'Drop columns containing zero populated data cells.',
                    count($emptyColNames),
                    array_slice($emptyColNames, 0, 10),
                    []
                );
                $deductBefore += 6;
                if (!$opts['drop_empty_cols']) {
                    $deductAfter += 6;
                }
            }

            $fixableRagged = $raggedShortCount + $raggedEmptyOverflowCount;
            if ($fixableRagged > 0) {
                $safeFixes[] = $this->makeIssue(
                    'fix_ragged_rows',
                    'fix_ragged_rows',
                    'warning',
                    'Align ' . $fixableRagged . ' ragged row' . ($fixableRagged === 1 ? '' : 's') . ' to ' . $colsTotal . ' columns',
                    'Rows shorter than the header or padded with empty trailing commas cause inconsistent column parsing.',
                    'Pad short rows with NA and trim trailing empty overflow cells.',
                    $fixableRagged,
                    [],
                    array_slice(array_merge($raggedShortExamples, $raggedEmptyOverflowExamples), 0, 5)
                );
                $deductBefore += 8;
                if (!$opts['fix_ragged_rows']) {
                    $deductAfter += 8;
                }
            }

            // Optional review fixes
            if ($unitCount > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'strip_units',
                    'strip_units',
                    'info',
                    'Strip recurring units/currency symbols in ' . $unitCount . ' cell' . ($unitCount === 1 ? '' : 's'),
                    'Embedded suffixes like % or mg/L keep quantitative columns stored as text labels.',
                    'Enable only after confirming all values in each flagged column share the same measurement scale.',
                    $unitCount,
                    $unitCols,
                    $unitExamples
                );
                $deductBefore += 5;
                if (!$opts['strip_units']) {
                    $deductAfter += 5;
                }
            }

            if ($censoredCount > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'censored_values',
                    'censored_policy',
                    'warning',
                    'Found ' . $censoredCount . ' censored assay reading' . ($censoredCount === 1 ? '' : 's') . ' (<x, >x, <LOD, BDL)',
                    'Below/above detection limit markers turn assay measurements into text unless an explicit substitution policy is chosen.',
                    'Choose Keep as-is, Convert to NA, or Half-LOD (<x -> x/2, >x -> x, symbolic -> NA) in the controls bar.',
                    $censoredCount,
                    $censoredCols,
                    $censoredExamples
                );
                $deductBefore += 6;
                if ($opts['censored_policy'] === 'keep') {
                    $deductAfter += 6;
                }
            }

            if ($mixedCount > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'coerce_mixed_numeric',
                    'coerce_mixed_numeric',
                    'warning',
                    'Coerce ' . $mixedCount . ' unparseable text value' . ($mixedCount === 1 ? '' : 's') . ' inside numeric columns to NA',
                    'Isolated typos (e.g. "5.2o") inside otherwise numeric columns block numeric modeling unless cleared.',
                    'Review the flagged examples before enabling coercion to NA.',
                    $mixedCount,
                    $mixedCols,
                    $mixedExamples
                );
                $deductBefore += 8;
                if (!$opts['coerce_mixed_numeric']) {
                    $deductAfter += 8;
                }
            }

            $detectedSentinels = array_values($sentinelAgg);
            if (count($detectedSentinels) > 0) {
                $sentTotal = 0;
                $sentCols = [];
                $sentExamples = [];
                $allSelected = true;
                foreach ($detectedSentinels as $ds) {
                    $sentTotal += $ds['count'];
                    foreach ($ds['columns'] as $sc) {
                        $this->addUniqueCapped($sentCols, $sc, 10);
                    }
                    if (count($sentExamples) < 5) {
                        $sentExamples[] = $ds['value'] . ' (' . $ds['count'] . 'x in ' . implode(', ', array_slice($ds['columns'], 0, 3)) . ')';
                    }
                    if (!$this->matchesSentinelLookup((float) $ds['value'], $ds['value'], $selectedSentinels)) {
                        $allSelected = false;
                    }
                }
                $optionalFixes[] = $this->makeIssue(
                    'sentinel_values',
                    'sentinel_values',
                    'warning',
                    'Review ' . $sentTotal . ' suspected sentinel missing code' . ($sentTotal === 1 ? '' : 's'),
                    'Placeholder numbers like -999 or 9999 distort means, correlations, scaling, and regression splits if treated as real measurements.',
                    'Select any confirmed placeholder code(s) to replace with NA inside numeric columns.',
                    $sentTotal,
                    $sentCols,
                    $sentExamples
                );
                $deductBefore += 7;
                if (!$allSelected) {
                    $deductAfter += 7;
                }
            }

            if ($labelCellCount > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'merge_label_variants',
                    'merge_label_variants',
                    'info',
                    'Merge ' . $labelCellCount . ' categorical casing/spacing variant' . ($labelCellCount === 1 ? '' : 's'),
                    'Mixed spellings such as "responder" and "Responder" split one biological class into multiple classes.',
                    'Map less frequent spellings to each group\'s most common original spelling.',
                    $labelCellCount,
                    $labelCols,
                    $labelExamples
                );
                $deductBefore += 6;
                if (!$opts['merge_label_variants']) {
                    $deductAfter += 6;
                }
            }

            if ($boolCellCount > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'standardize_booleans',
                    'standardize_booleans',
                    'info',
                    'Standardize mixed boolean values across ' . count($boolCols) . ' column' . (count($boolCols) === 1 ? '' : 's'),
                    'Combining styles like Yes/No with TRUE/FALSE or 1/0 fragments binary predictors and outcomes.',
                    'Unify mixed boolean columns consistently to Yes / No.',
                    $boolCellCount,
                    $boolCols,
                    $boolExamples
                );
                $deductBefore += 5;
                if (!$opts['standardize_booleans']) {
                    $deductAfter += 5;
                }
            }

            if ($duplicateRows > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'deduplicate_rows',
                    'deduplicate_rows',
                    'info',
                    'Remove ' . $duplicateRows . ' exact duplicate row' . ($duplicateRows === 1 ? '' : 's') . ($isSampled ? ' (in scanned window)' : ''),
                    'Repeated samples leak across cross-validation folds and optimistically bias ML accuracy estimates.',
                    'Drop identical duplicate rows while keeping the first occurrence.',
                    $duplicateRows,
                    [],
                    $duplicateExamples
                );
                $deductBefore += 5;
                if (!$opts['deduplicate_rows']) {
                    $deductAfter += 5;
                }
            }

            if (count($constantColNames) > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'drop_constant_cols',
                    'drop_constant_cols',
                    'info',
                    'Drop ' . count($constantColNames) . ' constant (zero-variance) column' . (count($constantColNames) === 1 ? '' : 's'),
                    'Columns holding only a single non-missing value cannot separate groups or contribute to scaling.',
                    'Remove here or enable the "zv" step in downstream PANDORA preprocessing.',
                    count($constantColNames),
                    array_slice($constantColNames, 0, 10),
                    []
                );
                $deductBefore += 4;
                if (!$opts['drop_constant_cols']) {
                    $deductAfter += 4;
                }
            }

            if (count($highNa50Names) > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'drop_high_na_cols',
                    'drop_high_na_threshold',
                    'info',
                    count($highNa50Names) . ' column' . (count($highNa50Names) === 1 ? '' : 's') . ' exceed 50% missing values',
                    'Very sparse variables destabilize imputation and reduce effective sample power.',
                    'Optionally drop columns exceeding 50%, 70%, or 90% missingness.',
                    count($highNa50Names),
                    array_slice($highNa50Names, 0, 10),
                    []
                );
                $deductBefore += 5;
                if ($opts['drop_high_na_threshold'] === 0) {
                    $deductAfter += 5;
                }
            }

            if ($headerInfo['special_char_count'] > 0) {
                $optionalFixes[] = $this->makeIssue(
                    'sanitize_header_chars',
                    'sanitize_header_chars',
                    'info',
                    'Clean special characters in ' . $headerInfo['special_char_count'] . ' column header' . ($headerInfo['special_char_count'] === 1 ? '' : 's'),
                    'Punctuation, slashes, brackets, or Unicode symbols inside headers can complicate downstream exports and scripts.',
                    'Optionally replace non-alphanumeric sequences with underscores (_).',
                    $headerInfo['special_char_count'],
                    array_slice($headerInfo['special_char_columns'], 0, 10),
                    array_slice($headerInfo['special_char_examples'], 0, 5)
                );
            }

            if ($isSuspectedTransposed) {
                $optionalFixes[] = $this->makeIssue(
                    'transpose_matrix',
                    'transpose',
                    'warning',
                    'Matrix may be transposed (' . $rowsTotal . ' rows x ' . $colsTotal . ' columns)',
                    'PANDORA expects samples/observations in rows and measured features/genes in columns.',
                    'Enable Transpose to swap rows and columns before saving.',
                    1,
                    [$this->displayHeader($headerInfo['cleaned'][0], 0)],
                    ['Current shape: ' . $rowsTotal . ' x ' . $colsTotal . ' -> transposed: ' . max(0, $colsTotal - 1) . ' x ' . ($rowsTotal + 1)]
                );
                $deductBefore += 12;
                if (!$opts['transpose']) {
                    $deductAfter += 12;
                }
            }

            // Advisories (never auto-edited)
            if ($excelGeneCount > 0) {
                $advisories[] = $this->makeIssue(
                    'excel_date_genes',
                    null,
                    'warning',
                    'Possible Excel date-mangled gene symbol' . ($excelGeneCount === 1 ? '' : 's') . ' (' . $excelGeneCount . ')',
                    'Microsoft Excel silently reformats gene symbols like MARCH1 or SEPT2 into dates such as 1-Mar or 2-Sep, which cannot be reliably reversed automatically.',
                    'Verify these labels against the original raw export file before publishing results.',
                    $excelGeneCount,
                    $excelGeneCols,
                    $excelGeneExamples
                );
                $deductBefore += 3;
                $deductAfter += 3;
            }

            if ($raggedNonEmptyOverflowCount > 0) {
                $advisories[] = $this->makeIssue(
                    'ragged_non_empty_overflow',
                    null,
                    'warning',
                    $raggedNonEmptyOverflowCount . ' row' . ($raggedNonEmptyOverflowCount === 1 ? '' : 's') . ' contain extra non-empty cells past column ' . $colsTotal,
                    'Unquoted delimiters inside text values shift extra fields past the header width; they are left untouched so data is never silently dropped.',
                    'Inspect the listed lines and quote fields containing delimiters in the source file.',
                    $raggedNonEmptyOverflowCount,
                    [],
                    $raggedNonEmptyOverflowExamples
                );
                $deductBefore += 8;
                $deductAfter += 8;
            }

            if ($col0DupCount > 0) {
                $advisories[] = $this->makeIssue(
                    'duplicate_sample_ids',
                    null,
                    'warning',
                    $col0DupCount . ' duplicate identifier' . ($col0DupCount === 1 ? '' : 's') . ' in "' . $this->displayHeader($headerInfo['cleaned'][0], 0) . '"',
                    'Repeated sample or subject IDs may indicate technical replicates or longitudinal measurements that require grouped splitting.',
                    'Confirm whether repeated IDs are intentional replicates or unintended duplicates.',
                    $col0DupCount,
                    [$this->displayHeader($headerInfo['cleaned'][0], 0)],
                    $col0DupExamples
                );
                $deductBefore += 3;
                $deductAfter += 3;
            }

            $scoreBefore = max(0, min(100, 100 - $deductBefore));
            $scoreAfter = max(0, min(100, 100 - $deductAfter));
            $hasRawBlocking = ($unclosedQuoteLine !== null || $colsTotal < 3 || $nonEmptyRows < 2);
            $hasAfterBlocking = ($hasRawBlocking || ($colsTotal >= 3 && $effectiveOutCols < 3) || ($nonEmptyRows >= 2 && $effectiveOutRows < 2));
            if ($hasRawBlocking) {
                $scoreBefore = min(35, $scoreBefore);
            }
            if ($hasAfterBlocking) {
                $scoreAfter = min(35, $scoreAfter);
            } elseif ($scoreAfter < $scoreBefore) {
                $scoreAfter = $scoreBefore;
            }

            $missingTokens = array_values($missingTokenMap);
            usort($missingTokens, function ($a, $b) {
                return $b['count'] <=> $a['count'];
            });

            $mlRecs = $this->buildMlRecommendations(
                $numericColIndices,
                $profiles,
                $headerInfo['cleaned'],
                $numStats,
                $colNaAfter,
                $colFreqSmall,
                $colFreqOverflow,
                $keptRowCount,
                $remainingCols,
                $compRowsChecked,
                $compSumOne,
                $compSumHundred,
                $censoredCount,
                $excelGeneCount
            );

            $summaryText = $this->buildSummaryText(
                $encInfo,
                $dialect,
                $delimiter,
                $rowsTotal,
                $colsTotal,
                $unclosedQuoteLine,
                $blocking,
                $safeFixes,
                $scoreBefore,
                $scoreAfter
            );

            return [
                'encoding' => $encInfo['encoding'],
                'has_bom' => $encInfo['has_bom'],
                'line_endings' => $encInfo['line_endings'],
                'has_nul_bytes' => $encInfo['has_nul_bytes'],
                'sep_directive' => $dialect['sep_directive'],
                'detected_delimiter' => $dialect['detected_delimiter'],
                'detected_skip_rows' => $dialect['detected_skip_rows'],
                'rows_total' => $rowsTotal,
                'cols_total' => $colsTotal,
                'scanned_rows' => $scannedRows,
                'is_sampled' => $isSampled,
                'unclosed_quote_line' => $unclosedQuoteLine,
                'rescued_numeric_cols' => $rescuedNumericCount,
                'score_before' => $scoreBefore,
                'score_after' => $scoreAfter,
                'has_blocking' => count($blocking) > 0,
                'has_fixable' => count($safeFixes) > 0,
                'summary_text' => $summaryText,
                'blocking' => $blocking,
                'safe_fixes' => $safeFixes,
                'optional_fixes' => $optionalFixes,
                'advisories' => $advisories,
                'missing_tokens' => $missingTokens,
                'detected_sentinels' => $detectedSentinels,
                'column_diagnostics' => $columnDiagnostics,
                'ml_recommendations' => $mlRecs,
                'sample' => [
                    'headers' => array_slice($rawHeaders, 0, 40),
                    'rows' => $sampleRows,
                ],
            ];
        } finally {
            if (file_exists($utf8Path)) {
                @unlink($utf8Path);
            }
        }
    }

    /**
     * Clean a delimited file in streaming passes and write UTF-8 RFC 4180 comma CSV output.
     *
     * @param string $srcPath
     * @param string $dstPath
     * @param array  $options
     * @return array Exact transformation summary counts
     */
    public function cleanFile(string $srcPath, string $dstPath, array $options = []): array
    {
        $opts = $this->normalizeOptions($options);
        $utf8Path = $this->createTempPath('csvdoc_clean_utf8_');
        $preTransposePath = $opts['transpose'] ? $this->createTempPath('csvdoc_clean_pre_') : null;
        $writeTarget = ($preTransposePath !== null) ? $preTransposePath : $dstPath;

        try {
            $encInfo = $this->normalizeEncodingToTempFile($srcPath, $utf8Path);
            $dialect = $this->detectDialectAndPreamble($utf8Path, $opts);
            $delimiter = $dialect['delimiter'];
            $skipRows = $dialect['skip_rows'];
            $customNaSet = $this->buildLowerSet($opts['custom_na_tokens']);
            $selectedSentinels = $this->buildSentinelLookup($opts['sentinel_values']);

            $fh = @fopen($utf8Path, 'rb');
            if ($fh === false) {
                throw new \RuntimeException('Failed to open normalized temporary file.');
            }

            try {
                for ($s = 0; $s < $skipRows && !feof($fh); $s++) {
                    if (fgets($fh) === false) {
                        break;
                    }
                }

                $unclosed = false;
                $linesRead = 0;
                $headerRecord = $this->readRfc4180Record($fh, $delimiter, $unclosed, $linesRead);
                if ($headerRecord === null || (count($headerRecord) === 1 && $headerRecord[0] === '' && feof($fh))) {
                    throw new \RuntimeException('Input file is empty after skipping preamble rows.');
                }

                if ($opts['header_override'] !== null) {
                    $rawHeaders = $opts['header_override'];
                    if (count($headerRecord) > count($rawHeaders)) {
                        for ($k = count($rawHeaders); $k < count($headerRecord); $k++) {
                            $rawHeaders[] = $headerRecord[$k];
                        }
                    }
                } else {
                    $rawHeaders = $headerRecord;
                }

                $colsIn = count($rawHeaders);
                $startDataOffset = ftell($fh);
                if ($startDataOffset === false) {
                    $startDataOffset = 0;
                }

                // Pass 1: streaming column classification (O(cols) bounded memory)
                $colStats = $this->initPass1Stats($colsIn, $opts['merge_label_variants'], false);
                $rowsIn = 0;
                $nonEmptyRows = 0;

                $recUnclosed = false;
                $recLines = 0;
                while (($row = $this->readRfc4180Record($fh, $delimiter, $recUnclosed, $recLines)) !== null) {
                    $rowsIn++;
                    if ($this->isEmptyRow($row)) {
                        continue;
                    }
                    $nonEmptyRows++;
                    $limit = min(count($row), $colsIn);
                    for ($c = 0; $c < $limit; $c++) {
                        $wsChanged = false;
                        $trimmed = $this->stripInvisibleAndTrim($row[$c], $wsChanged);
                        $this->accumulatePass1Cell(
                            $colStats[$c],
                            $trimmed,
                            $customNaSet,
                            $opts['merge_label_variants'],
                            false,
                            0
                        );
                    }
                }

                $headerInfo = $this->planHeaders($rawHeaders, $opts['trim_whitespace'], $opts['fix_headers'], $opts['sanitize_header_chars']);
                $profiles = $this->finalizePass1Profiles($colStats, $headerInfo, $delimiter, $nonEmptyRows, $opts);
                unset($colStats);

                // Optional streaming Pass 1b when post-transform constant or high-NA column drops are enabled
                $colNaCount = array_fill(0, $colsIn, 0);
                $colFirstVal = array_fill(0, $colsIn, null);
                $colHasSecond = array_fill(0, $colsIn, false);
                $keptDataRowsPass = $opts['drop_empty_rows'] ? $nonEmptyRows : $rowsIn;

                if (($opts['drop_constant_cols'] || $opts['drop_high_na_threshold'] > 0) && $keptDataRowsPass > 0) {
                    fseek($fh, $startDataOffset);
                    $recUnclosed = false;
                $recLines = 0;
                while (($row = $this->readRfc4180Record($fh, $delimiter, $recUnclosed, $recLines)) !== null) {
                        if ($opts['drop_empty_rows'] && $this->isEmptyRow($row)) {
                            continue;
                        }
                        $rLen = count($row);
                        for ($c = 0; $c < $colsIn; $c++) {
                            $rawCell = ($c < $rLen) ? $row[$c] : '';
                            $ev = null;
                            $val = $this->transformCell(
                                $rawCell,
                                ($c >= $rLen),
                                $profiles[$c],
                                $opts,
                                $customNaSet,
                                $selectedSentinels,
                                $ev,
                                false
                            );
                            $vt = trim($val);
                            if ($vt === '' || $vt === 'NA') {
                                $colNaCount[$c]++;
                            } elseif ($colFirstVal[$c] === null) {
                                $colFirstVal[$c] = $vt;
                            } elseif (!$colHasSecond[$c] && $colFirstVal[$c] !== $vt) {
                                $colHasSecond[$c] = true;
                            }
                        }
                    }
                }

                $keepColIndices = [];
                $emptyColsDropped = 0;
                $highNaColsDropped = 0;
                $constantColsDropped = 0;

                for ($c = 0; $c < $colsIn; $c++) {
                    $isEmptyCol = ($keptDataRowsPass > 0 && $profiles[$c]['non_empty_count'] === 0);
                    if ($isEmptyCol && $opts['drop_empty_cols']) {
                        $emptyColsDropped++;
                        continue;
                    }
                    if ($opts['drop_high_na_threshold'] > 0 && $keptDataRowsPass > 0) {
                        $naPct = ($colNaCount[$c] / $keptDataRowsPass) * 100.0;
                        if ($naPct > $opts['drop_high_na_threshold']) {
                            $highNaColsDropped++;
                            continue;
                        }
                    }
                    if ($opts['drop_constant_cols'] && $keptDataRowsPass >= 2 && $colFirstVal[$c] !== null && !$colHasSecond[$c]) {
                        $constantColsDropped++;
                        continue;
                    }
                    $keepColIndices[] = $c;
                }

                // Re-plan headers strictly over kept columns so duplicate numbering matches emitted table
                $keptRawHeaders = [];
                foreach ($keepColIndices as $ci) {
                    $keptRawHeaders[] = $rawHeaders[$ci];
                }
                $keptHeaderInfo = $this->planHeaders($keptRawHeaders, $opts['trim_whitespace'], $opts['fix_headers'], $opts['sanitize_header_chars']);
                $outHeaders = $keptHeaderInfo['cleaned'];
                $headersRenamed = 0;
                for ($i = 0; $i < count($keepColIndices); $i++) {
                    if ($outHeaders[$i] !== $keptRawHeaders[$i]) {
                        $headersRenamed++;
                    }
                }

                $extractedUnits = [];
                $labelMergeMap = [];
                foreach ($keepColIndices as $pos => $ci) {
                    $colTitle = $outHeaders[$pos];
                    if ($opts['strip_units'] && $profiles[$ci]['dominant_unit'] !== null) {
                        $extractedUnits[$colTitle] = $profiles[$ci]['dominant_unit'];
                    }
                    if ($opts['merge_label_variants'] && !empty($profiles[$ci]['label_merge_map'])) {
                        $labelMergeMap[$colTitle] = $profiles[$ci]['label_merge_map'];
                    }
                }

                // Pass 2: stream transformed records to destination file
                $out = @fopen($writeTarget, 'wb');
                if ($out === false) {
                    throw new \RuntimeException('Failed to open output CSV file for writing.');
                }

                $summary = [
                    'na_tokens_replaced' => 0,
                    'inf_replaced' => 0,
                    'decimal_commas_fixed' => 0,
                    'thousands_stripped' => 0,
                    'units_stripped' => 0,
                    'censored_transformed' => 0,
                    'mixed_coerced' => 0,
                    'sentinels_replaced' => 0,
                    'labels_merged' => 0,
                    'booleans_standardized' => 0,
                    'whitespace_trimmed' => 0,
                    'headers_renamed' => $headersRenamed,
                    'empty_rows_dropped' => 0,
                    'empty_cols_dropped' => $emptyColsDropped,
                    'ragged_rows_fixed' => 0,
                    'duplicates_removed' => 0,
                    'constant_cols_dropped' => $constantColsDropped,
                    'high_na_cols_dropped' => $highNaColsDropped,
                    'transposed' => false,
                    'rows_in' => $rowsIn,
                    'cols_in' => $colsIn,
                    'rows_out' => 0,
                    'cols_out' => count($keepColIndices),
                    'extracted_units' => $extractedUnits,
                    'label_merge_map' => $labelMergeMap,
                    'encoding_source' => $encInfo['encoding'],
                    'bom_removed' => $encInfo['has_bom'],
                    'nul_bytes_stripped' => $encInfo['has_nul_bytes'],
                    'line_endings_source' => $encInfo['line_endings'],
                    'delimiter_source' => $delimiter,
                    'rows_skipped' => $skipRows,
                    'dedup_cap_reached' => false,
                    'warnings' => [],
                ];

                $seenHashes = [];
                $maxEmittedWidth = count($keepColIndices);

                try {
                    if (fwrite($out, $this->formatCsvLine($outHeaders)) === false) {
                        throw new \RuntimeException('Failed writing header row to output CSV.');
                    }

                    fseek($fh, $startDataOffset);
                    $recUnclosed = false;
                $recLines = 0;
                while (($row = $this->readRfc4180Record($fh, $delimiter, $recUnclosed, $recLines)) !== null) {
                        if ($this->isEmptyRow($row) && $opts['drop_empty_rows']) {
                            $summary['empty_rows_dropped']++;
                            continue;
                        }

                        $rLen = count($row);
                        $effectiveLen = $rLen;
                        $raggedFixed = false;

                        if ($opts['fix_ragged_rows']) {
                            if ($rLen < $colsIn) {
                                $raggedFixed = true;
                            } elseif ($rLen > $colsIn) {
                                while ($effectiveLen > $colsIn && trim($row[$effectiveLen - 1]) === '') {
                                    $effectiveLen--;
                                    $raggedFixed = true;
                                }
                            }
                        }

                        if ($raggedFixed) {
                            $summary['ragged_rows_fixed']++;
                        }

                        $outRow = [];
                        foreach ($keepColIndices as $ci) {
                            $wasMissingSlot = ($ci >= $effectiveLen);
                            if ($wasMissingSlot && !$opts['fix_ragged_rows']) {
                                continue;
                            }
                            $rawCell = $wasMissingSlot ? '' : $row[$ci];
                            if ($opts['trim_whitespace'] && !$wasMissingSlot) {
                                $wsChanged = false;
                                $this->stripInvisibleAndTrim($rawCell, $wsChanged);
                                if ($wsChanged) {
                                    $summary['whitespace_trimmed']++;
                                }
                            }

                            $ev = null;
                            $transformed = $this->transformCell(
                                $rawCell,
                                $wasMissingSlot,
                                $profiles[$ci],
                                $opts,
                                $customNaSet,
                                $selectedSentinels,
                                $ev,
                                false
                            );

                            if ($ev !== null && !empty($ev['applied'])) {
                                $k = $ev['kind'];
                                if ($k === 'na_unambiguous' || $k === 'na_numeric_only' || $k === 'na_custom') {
                                    $summary['na_tokens_replaced']++;
                                } elseif ($k === 'infinity') {
                                    $summary['inf_replaced']++;
                                } elseif ($k === 'decimal_comma') {
                                    $summary['decimal_commas_fixed']++;
                                } elseif ($k === 'thousands') {
                                    $summary['thousands_stripped']++;
                                } elseif ($k === 'unit') {
                                    $summary['units_stripped']++;
                                    if (!empty($ev['sub_kind'])) {
                                        if ($ev['sub_kind'] === 'decimal_comma') {
                                            $summary['decimal_commas_fixed']++;
                                        } elseif ($ev['sub_kind'] === 'thousands') {
                                            $summary['thousands_stripped']++;
                                        }
                                    }
                                } elseif ($k === 'censored') {
                                    $summary['censored_transformed']++;
                                } elseif ($k === 'mixed_typo') {
                                    $summary['mixed_coerced']++;
                                } elseif ($k === 'sentinel') {
                                    $summary['sentinels_replaced']++;
                                } elseif ($k === 'label_variant') {
                                    $summary['labels_merged']++;
                                } elseif ($k === 'boolean_variant') {
                                    $summary['booleans_standardized']++;
                                }
                            }

                            $outRow[] = $transformed;
                        }

                        // Preserve non-empty overflow cells so data is never silently discarded
                        if ($effectiveLen > $colsIn) {
                            for ($e = $colsIn; $e < $effectiveLen; $e++) {
                                $extraVal = $row[$e];
                                if ($opts['trim_whitespace']) {
                                    $wsChanged = false;
                                    $extraVal = $this->stripInvisibleAndTrim($extraVal, $wsChanged);
                                    if ($wsChanged) {
                                        $summary['whitespace_trimmed']++;
                                    }
                                }
                                $outRow[] = $extraVal;
                            }
                        }

                        if ($opts['deduplicate_rows']) {
                            $digest = hash('sha256', implode("\x1F", $outRow), true);
                            if (isset($seenHashes[$digest])) {
                                $summary['duplicates_removed']++;
                                continue;
                            }
                            if (count($seenHashes) < self::MAX_DEDUP_HASHES) {
                                $seenHashes[$digest] = true;
                            } elseif (!$summary['dedup_cap_reached']) {
                                $summary['dedup_cap_reached'] = true;
                                $summary['warnings'][] = 'Duplicate row hash tracking reached the ' . self::MAX_DEDUP_HASHES . '-row safety cap; later unique rows were streamed without adding further hashes.';
                            }
                        }

                        if (count($outRow) > $maxEmittedWidth) {
                            $maxEmittedWidth = count($outRow);
                        }

                        if (fwrite($out, $this->formatCsvLine($outRow)) === false) {
                            throw new \RuntimeException('Failed writing row to output CSV.');
                        }
                        $summary['rows_out']++;
                    }
                } finally {
                    fclose($out);
                    unset($seenHashes);
                }
            } finally {
                fclose($fh);
            }

            if ($preTransposePath !== null) {
                $totalRows = $summary['rows_out'] + 1;
                $totalCells = $totalRows * $maxEmittedWidth;
                if ($totalCells > self::MAX_TRANSPOSE_CELLS) {
                    throw new \RuntimeException(
                        'Transpose exceeds the maximum supported limit of ' . number_format(self::MAX_TRANSPOSE_CELLS) . ' cells (' . number_format($totalCells) . ' cells requested).'
                    );
                }
                $dims = $this->transposeCsvFile($preTransposePath, $dstPath, $maxEmittedWidth);
                $summary['transposed'] = true;
                $summary['rows_out'] = $dims['rows_out'];
                $summary['cols_out'] = $dims['cols_out'];
            }

            return $summary;
        } finally {
            if (file_exists($utf8Path)) {
                @unlink($utf8Path);
            }
            if ($preTransposePath !== null && file_exists($preTransposePath)) {
                @unlink($preTransposePath);
            }
        }
    }

    /**
     * Transpose a clean RFC 4180 comma-delimited UTF-8 file.
     *
     * @param string $srcPath
     * @param string $dstPath
     * @param int    $maxCols
     * @return array
     */
    private function transposeCsvFile(string $srcPath, string $dstPath, int $maxCols): array
    {
        $in = @fopen($srcPath, 'rb');
        if ($in === false) {
            throw new \RuntimeException('Failed to open intermediate file for transposition.');
        }

        $matrix = [];
        try {
            while (($row = $this->readRfc4180Record($in, ',', $unclosed, $linesRead)) !== null) {
                $cnt = count($row);
                for ($i = $cnt; $i < $maxCols; $i++) {
                    $row[] = 'NA';
                }
                $matrix[] = $row;
            }
        } finally {
            fclose($in);
        }

        $origRows = count($matrix);
        $out = @fopen($dstPath, 'wb');
        if ($out === false) {
            throw new \RuntimeException('Failed to open destination file for transposition.');
        }

        try {
            for ($c = 0; $c < $maxCols; $c++) {
                $tRow = [];
                for ($r = 0; $r < $origRows; $r++) {
                    $tRow[] = $matrix[$r][$c];
                }
                if (fwrite($out, $this->formatCsvLine($tRow)) === false) {
                    throw new \RuntimeException('Failed writing transposed CSV output.');
                }
            }
        } finally {
            fclose($out);
        }

        return [
            'rows_out' => max(0, $maxCols - 1),
            'cols_out' => $origRows,
        ];
    }

    /**
     * Initialize Pass 1 per-column accumulator records.
     *
     * @param int  $cols
     * @param bool $trackLabels
     * @param bool $trackReservoir
     * @return array
     */
    private function initPass1Stats(int $cols, bool $trackLabels, bool $trackReservoir): array
    {
        $stats = [];
        for ($c = 0; $c < $cols; $c++) {
            $stats[$c] = [
                'non_empty' => 0,
                'canonical_na' => 0,
                'unambig_na' => 0,
                'custom_na' => 0,
                'num_only_na' => 0,
                'inf' => 0,
                'std_num' => 0,
                'dot_decimal' => 0,
                'eu_strict' => 0,
                'ambig_comma3' => 0,
                'thou_strict' => 0,
                'censored' => 0,
                'unit_total' => 0,
                'unit_counts' => [],
                'bool_count' => 0,
                'bool_families' => [],
                'other_text' => 0,
                'sentinel_hits' => [],
                'reservoir' => $trackReservoir ? [] : null,
                'num_seen' => 0,
                'labels' => $trackLabels ? [] : null,
                'label_overflow' => !$trackLabels,
            ];
        }
        return $stats;
    }

    /**
     * Update Pass 1 counters for a single trimmed cell value.
     *
     * @param array  $st
     * @param string $trimmed
     * @param array  $customNaSet
     * @param bool   $trackLabels
     * @param bool   $trackReservoir
     * @param int    $reservoirCap
     * @return void
     */
    private function accumulatePass1Cell(
        array &$st,
        string $trimmed,
        array $customNaSet,
        bool $trackLabels,
        bool $trackReservoir,
        int $reservoirCap
    ): void {
        if ($trimmed === '') {
            return;
        }
        $st['non_empty']++;
        if ($trimmed === 'NA') {
            $st['canonical_na']++;
            return;
        }
        $low = $this->toLower($trimmed);

        if (isset(self::UNAMBIGUOUS_NA_TOKENS[$low])) {
            $st['unambig_na']++;
            return;
        }
        if (isset($customNaSet[$low])) {
            $st['custom_na']++;
            return;
        }
        if (isset(self::INFINITY_TOKENS[$low])) {
            $st['inf']++;
            return;
        }

        if (isset(self::BOOLEAN_LEXICON[$low])) {
            $st['bool_count']++;
            $st['bool_families'][self::BOOLEAN_LEXICON[$low]['family']] = true;
        }

        $parsedFloat = null;
        if ($this->isStandardNumber($trimmed)) {
            $st['std_num']++;
            if (strpos($trimmed, '.') !== false) {
                $st['dot_decimal']++;
            }
            $parsedFloat = (float) $trimmed;
        } elseif (($euStrict = $this->parseEuropeanDecimal($trimmed, false)) !== null) {
            $st['eu_strict']++;
            $parsedFloat = (float) $euStrict;
        } elseif (preg_match('/^[+-]?[1-9]\d{0,2},\d{3}$/', $trimmed) === 1) {
            $st['ambig_comma3']++;
        } elseif (($thou = $this->parseThousandsNumber($trimmed)) !== null) {
            $st['thou_strict']++;
            $parsedFloat = (float) $thou;
        } elseif (isset(self::NUMERIC_ONLY_NA_TOKENS[$low])) {
            $st['num_only_na']++;
        } elseif ($this->parseCensoredValue($trimmed) !== null) {
            $st['censored']++;
        } elseif (($unitInfo = $this->parseUnitValue($trimmed)) !== null) {
            $st['unit_total']++;
            $uKey = $unitInfo['unit'];
            if (!isset($st['unit_counts'][$uKey])) {
                if (count($st['unit_counts']) < 12) {
                    $st['unit_counts'][$uKey] = 1;
                }
            } else {
                $st['unit_counts'][$uKey]++;
            }
        } else {
            $st['other_text']++;
        }

        if ($parsedFloat !== null && is_finite($parsedFloat)) {
            foreach (self::SENTINEL_CANDIDATES as $cand) {
                if (abs($parsedFloat - (float) $cand) < 1e-9) {
                    if (!isset($st['sentinel_hits'][$cand])) {
                        $st['sentinel_hits'][$cand] = 0;
                    }
                    $st['sentinel_hits'][$cand]++;
                }
            }
            if ($trackReservoir) {
                $st['num_seen']++;
                if (count($st['reservoir']) < $reservoirCap) {
                    $st['reservoir'][] = $parsedFloat;
                } else {
                    // Deterministic pseudo-random slot keeps diagnostics reproducible across calls
                    $slot = (int) (abs((int) crc32((string) $st['num_seen'])) % $st['num_seen']);
                    if ($slot < $reservoirCap) {
                        $st['reservoir'][$slot] = $parsedFloat;
                    }
                }
            }
        }

        if ($trackLabels && !$st['label_overflow']) {
            if (strlen($trimmed) > 120) {
                $st['label_overflow'] = true;
                $st['labels'] = null;
            } else {
                $normKey = $this->toLower((string) preg_replace('/\s+/', ' ', $trimmed));
                if (!isset($st['labels'][$normKey])) {
                    if (count($st['labels']) >= self::MAX_LABEL_KEYS) {
                        $st['label_overflow'] = true;
                        $st['labels'] = null;
                    } else {
                        $st['labels'][$normKey] = [$trimmed => 1];
                    }
                } else {
                    if (!isset($st['labels'][$normKey][$trimmed])) {
                        if (count($st['labels'][$normKey]) < 15) {
                            $st['labels'][$normKey][$trimmed] = 1;
                        }
                    } else {
                        $st['labels'][$normKey][$trimmed]++;
                    }
                }
            }
        }
    }

    /**
     * Resolve per-column semantic profiles after Pass 1 completes.
     *
     * @param array  $colStats
     * @param array  $headerInfo
     * @param string $delimiter
     * @param int    $nonEmptyRows
     * @param array  $opts
     * @return array
     */
    private function finalizePass1Profiles(array $colStats, array $headerInfo, string $delimiter, int $nonEmptyRows, array $opts): array
    {
        $profiles = [];
        $cols = count($colStats);

        for ($c = 0; $c < $cols; $c++) {
            $st = $colStats[$c];
            $nonMissing = $st['non_empty'] - $st['canonical_na'] - $st['unambig_na'] - $st['custom_na'] - $st['inf'];
            $isMixedBoolean = ($nonMissing >= 2 && $st['bool_count'] === $nonMissing && count($st['bool_families']) >= 2);
            $isPureBoolean = ($nonMissing >= 1 && $st['bool_count'] === $nonMissing && !isset($st['bool_families']['num_01']));

            $isEuDecimal = false;
            if ($st['eu_strict'] > 0 && $st['thou_strict'] === 0) {
                $isEuDecimal = true;
            } elseif ($st['ambig_comma3'] > 0 && $delimiter !== ',' && $st['thou_strict'] === 0 && $st['dot_decimal'] === 0) {
                $isEuDecimal = true;
            }

            $euCount = $isEuDecimal ? ($st['eu_strict'] + $st['ambig_comma3']) : $st['eu_strict'];
            $thouCount = $isEuDecimal ? $st['thou_strict'] : ($st['thou_strict'] + $st['ambig_comma3']);
            $numCore = $st['std_num'] + $euCount + $thouCount + $st['censored'];

            $denomExclNumNa = max(0, $nonMissing - $st['num_only_na']);
            $dominantUnit = null;
            if ($st['unit_total'] >= 1 && $denomExclNumNa > 0 && !$isMixedBoolean) {
                $numOrUnitRatio = ($numCore + $st['unit_total']) / $denomExclNumNa;
                if ($numOrUnitRatio >= 0.70) {
                    arsort($st['unit_counts']);
                    $keys = array_keys($st['unit_counts']);
                    if (count($keys) > 0 && $st['unit_counts'][$keys[0]] >= 1) {
                        $dominantUnit = $keys[0];
                    }
                }
            }

            $isNumeric = false;
            if (!$isMixedBoolean && $nonMissing > 0 && $denomExclNumNa > 0) {
                $numEvidence = $numCore;
                if ($numEvidence >= 1 && ($numEvidence / $denomExclNumNa) >= 0.60 && ($numEvidence / $nonMissing) >= 0.30) {
                    $isNumeric = true;
                } elseif ($opts['strip_units'] && $dominantUnit !== null && (($numCore + $st['unit_total']) / $denomExclNumNa) >= 0.70) {
                    $isNumeric = true;
                }
            }

            $labelMergeMap = [];
            if (!$isNumeric && !$isMixedBoolean && $dominantUnit === null && !$st['label_overflow'] && is_array($st['labels'])) {
                $keyCount = count($st['labels']);
                if ($keyCount >= 2 && $keyCount <= self::MAX_LABEL_KEYS && !$this->isIdLikeHeader($headerInfo['trimmed'][$c])) {
                    foreach ($st['labels'] as $variants) {
                        if (count($variants) < 2) {
                            continue;
                        }
                        $canonical = $this->pickCanonicalLabel($variants);
                        foreach ($variants as $rawVariant => $cnt) {
                            if ($rawVariant !== $canonical) {
                                $labelMergeMap[$rawVariant] = $canonical;
                            }
                        }
                    }
                }
            }

            $profiles[$c] = [
                'non_empty_count' => $st['non_empty'],
                'non_missing' => $nonMissing,
                'std_num' => $st['std_num'],
                'is_numeric' => $isNumeric,
                'is_eu_decimal' => $isEuDecimal,
                'has_eu_decimal' => ($euCount > 0),
                'has_thousands' => ($thouCount > 0),
                'dominant_unit' => $dominantUnit,
                'is_mixed_boolean' => $isMixedBoolean,
                'is_pure_boolean' => $isPureBoolean,
                'na_token_hits' => $st['unambig_na'] + $st['custom_na'] + ($isNumeric ? $st['num_only_na'] : 0),
                'inf_hits' => $st['inf'],
                'censored_hits' => $isNumeric ? $st['censored'] : 0,
                'mixed_hits' => $isNumeric ? ($st['other_text'] + ($dominantUnit === null ? $st['unit_total'] : 0)) : 0,
                'label_merge_map' => $labelMergeMap,
                'sentinels' => [],
            ];
        }

        return $profiles;
    }

    /**
     * Transform a single cell according to column profile and active options.
     *
     * @param string     $rawCell
     * @param bool       $wasMissingSlot
     * @param array      $prof
     * @param array      $opts
     * @param array      $customNaSet
     * @param array      $selectedSentinels
     * @param array|null $event
     * @param bool       $inspectMode
     * @return string
     */
    private function transformCell(
        string $rawCell,
        bool $wasMissingSlot,
        array $prof,
        array $opts,
        array $customNaSet,
        array $selectedSentinels,
        ?array &$event,
        bool $inspectMode
    ): string {
        $event = null;
        if ($wasMissingSlot) {
            return $opts['standardize_na'] ? 'NA' : '';
        }

        $wsChanged = false;
        $trimmed = $this->stripInvisibleAndTrim($rawCell, $wsChanged);
        $base = $opts['trim_whitespace'] ? $trimmed : $rawCell;

        if ($trimmed === '') {
            return $base;
        }

        $low = $this->toLower($trimmed);

        // Already canonical NA
        if ($trimmed === 'NA') {
            return 'NA';
        }

        if (isset(self::UNAMBIGUOUS_NA_TOKENS[$low])) {
            $applied = $opts['standardize_na'];
            $event = ['kind' => 'na_unambiguous', 'applied' => $applied, 'suggested' => 'NA'];
            return $applied ? 'NA' : $base;
        }

        if (isset($customNaSet[$low])) {
            $applied = $opts['standardize_na'];
            $event = ['kind' => 'na_custom', 'applied' => $applied, 'suggested' => 'NA'];
            return $applied ? 'NA' : $base;
        }

        if (isset(self::INFINITY_TOKENS[$low])) {
            $applied = $opts['convert_inf'];
            $event = ['kind' => 'infinity', 'applied' => $applied, 'suggested' => 'NA'];
            return $applied ? 'NA' : $base;
        }

        if ($prof['is_numeric'] && isset(self::NUMERIC_ONLY_NA_TOKENS[$low])) {
            $applied = $opts['standardize_na'];
            $event = ['kind' => 'na_numeric_only', 'applied' => $applied, 'suggested' => 'NA'];
            return $applied ? 'NA' : $base;
        }

        // Mixed boolean standardization (checked before isStandardNumber so 1/0 map to Yes/No)
        if ($prof['is_mixed_boolean'] && isset(self::BOOLEAN_LEXICON[$low])) {
            $canonBool = self::BOOLEAN_LEXICON[$low]['canonical'];
            if ($trimmed !== $canonBool) {
                $applied = $opts['standardize_booleans'];
                $event = ['kind' => 'boolean_variant', 'applied' => $applied, 'suggested' => $canonBool];
                return $applied ? $canonBool : $base;
            }
            return $base;
        }

        // Standard numeric literal (check user-selected sentinels)
        if ($this->isStandardNumber($trimmed)) {
            if ($prof['is_numeric'] && !empty($selectedSentinels)) {
                if ($this->matchesSentinelLookup((float) $trimmed, $trimmed, $selectedSentinels)) {
                    $event = ['kind' => 'sentinel', 'applied' => true, 'suggested' => 'NA'];
                    return 'NA';
                }
            }
            return $base;
        }

        // Localized European decimal comma
        if ($prof['is_eu_decimal']) {
            $eu = $this->parseEuropeanDecimal($trimmed, true);
            if ($eu !== null) {
                $applied = $opts['fix_decimal_comma'];
                if ($applied && $prof['is_numeric'] && !empty($selectedSentinels) && $this->matchesSentinelLookup((float) $eu, $eu, $selectedSentinels)) {
                    $event = ['kind' => 'sentinel', 'applied' => true, 'suggested' => 'NA'];
                    return 'NA';
                }
                $event = ['kind' => 'decimal_comma', 'applied' => $applied, 'suggested' => $eu];
                return $applied ? $eu : $base;
            }
        } elseif (($euStrict = $this->parseEuropeanDecimal($trimmed, false)) !== null && $prof['is_numeric']) {
            $applied = $opts['fix_decimal_comma'];
            $event = ['kind' => 'decimal_comma', 'applied' => $applied, 'suggested' => $euStrict];
            return $applied ? $euStrict : $base;
        }

        // Thousands grouping separator
        if ($prof['is_numeric']) {
            $thou = $this->parseThousandsNumber($trimmed);
            if ($thou !== null) {
                $applied = $opts['strip_thousands'];
                if ($applied && !empty($selectedSentinels) && $this->matchesSentinelLookup((float) $thou, $thou, $selectedSentinels)) {
                    $event = ['kind' => 'sentinel', 'applied' => true, 'suggested' => 'NA'];
                    return 'NA';
                }
                $event = ['kind' => 'thousands', 'applied' => $applied, 'suggested' => $thou];
                return $applied ? $thou : $base;
            }
        }

        // Recurring prefix/suffix measurement units (only dominant unit for column)
        if ($prof['dominant_unit'] !== null) {
            $unitInfo = $this->parseUnitValue($trimmed);
            if ($unitInfo !== null && $unitInfo['unit'] === $prof['dominant_unit']) {
                $subKind = null;
                $canon = $this->extractCanonicalNumber(
                    $unitInfo['num_raw'],
                    $opts['fix_decimal_comma'] || $inspectMode,
                    $opts['strip_thousands'] || $inspectMode,
                    $prof['is_eu_decimal'],
                    $subKind
                );
                if ($canon !== null) {
                    $applied = $opts['strip_units'];
                    $event = ['kind' => 'unit', 'applied' => $applied, 'suggested' => $canon, 'sub_kind' => $subKind];
                    return $applied ? $canon : $base;
                }
            }
        }

        // Censored readings (<x, <=x, >x, >=x, <LOD, BDL, ...)
        if ($prof['is_numeric'] || $prof['dominant_unit'] !== null) {
            $cens = $this->parseCensoredValue($trimmed);
            if ($cens !== null) {
                $policy = $opts['censored_policy'];
                if ($policy === 'na') {
                    $event = ['kind' => 'censored', 'applied' => true, 'suggested' => 'NA'];
                    return 'NA';
                }
                if ($policy === 'half_lod') {
                    if ($cens['op'] === '<' || $cens['op'] === '<=') {
                        $rep = $this->formatFloat($cens['num'] / 2.0);
                    } elseif ($cens['op'] === '>' || $cens['op'] === '>=') {
                        $rep = $this->formatFloat($cens['num']);
                    } else {
                        $rep = 'NA';
                    }
                    $event = ['kind' => 'censored', 'applied' => true, 'suggested' => $rep];
                    return $rep;
                }
                $event = ['kind' => 'censored', 'applied' => false, 'suggested' => 'NA'];
                return $base;
            }
        }

        // Residual mixed-type unparseable text inside predominantly numeric column
        if ($prof['is_numeric']) {
            $applied = $opts['coerce_mixed_numeric'];
            $event = ['kind' => 'mixed_typo', 'applied' => $applied, 'suggested' => 'NA'];
            return $applied ? 'NA' : $base;
        }

        // Categorical case/whitespace variant merging
        if (!empty($prof['label_merge_map']) && isset($prof['label_merge_map'][$trimmed])) {
            $canonLabel = $prof['label_merge_map'][$trimmed];
            $applied = $opts['merge_label_variants'];
            $event = ['kind' => 'label_variant', 'applied' => $applied, 'suggested' => $canonLabel];
            return $applied ? $canonLabel : $base;
        }

        return $base;
    }

    /**
     * Plan cleaned header names and collect header-level diagnostic details.
     *
     * @param array $rawHeaders
     * @param bool  $trimWs
     * @param bool  $fixHeaders
     * @param bool  $sanitizeChars
     * @return array
     */
    private function planHeaders(array $rawHeaders, bool $trimWs, bool $fixHeaders, bool $sanitizeChars): array
    {
        $trimmedList = [];
        $cleaned = [];
        $seen = [];
        $issueCount = 0;
        $issueCols = [];
        $examples = [];
        $specialCount = 0;
        $specialCols = [];
        $specialExamples = [];

        $count = count($rawHeaders);
        for ($i = 0; $i < $count; $i++) {
            $raw = (string) $rawHeaders[$i];
            $hadNewline = (strpos($raw, "\n") !== false || strpos($raw, "\r") !== false);
            $wsChanged = false;
            $trimmed = $this->stripInvisibleAndTrim($raw, $wsChanged);
            $trimmedList[] = $trimmed;

            $work = ($trimWs || $fixHeaders) ? $trimmed : $raw;
            $wasBlank = ($trimmed === '');

            if ($wasBlank) {
                $issueCount++;
                $fallback = 'Column_' . ($i + 1);
                $issueCols[] = $fallback;
                if (count($examples) < 5) {
                    $examples[] = 'Col ' . ($i + 1) . ': (blank) -> "' . $fallback . '"';
                }
                if ($fixHeaders) {
                    $work = $fallback;
                }
            } elseif ($hadNewline) {
                $issueCount++;
                $issueCols[] = $trimmed;
                if (count($examples) < 5) {
                    $examples[] = 'Col ' . ($i + 1) . ': multiline header -> "' . $this->truncatePreview($trimmed) . '"';
                }
            }

            if (!$wasBlank && preg_match('/[^A-Za-z0-9_]/', $trimmed) === 1) {
                $san = trim((string) preg_replace('/[^A-Za-z0-9_]+/', '_', $trimmed), '_');
                if ($san === '') {
                    $san = 'Column_' . ($i + 1);
                }
                if ($san !== $trimmed) {
                    $specialCount++;
                    $specialCols[] = $trimmed;
                    if (count($specialExamples) < 5) {
                        $specialExamples[] = '"' . $this->truncatePreview($trimmed) . '" -> "' . $this->truncatePreview($san) . '"';
                    }
                    if ($sanitizeChars) {
                        $work = $san;
                    }
                }
            }

            $dedupKey = ($trimmed === '') ? '' : $work;
            if (!$wasBlank && isset($seen[$dedupKey])) {
                $issueCount++;
                $n = $seen[$dedupKey] + 1;
                $candidate = $work . '_' . $n;
                while (isset($seen[$candidate])) {
                    $n++;
                    $candidate = $work . '_' . $n;
                }
                $seen[$dedupKey] = $n;
                $issueCols[] = $work;
                if (count($examples) < 5) {
                    $examples[] = 'Col ' . ($i + 1) . ': duplicate "' . $this->truncatePreview($work) . '" -> "' . $this->truncatePreview($candidate) . '"';
                }
                if ($fixHeaders) {
                    $work = $candidate;
                    $seen[$work] = 1;
                }
            } else {
                if ($work !== '') {
                    $seen[$work] = 1;
                }
            }

            $cleaned[] = $work;
        }

        return [
            'raw' => $rawHeaders,
            'trimmed' => $trimmedList,
            'cleaned' => $cleaned,
            'issue_count' => $issueCount,
            'issue_columns' => array_values(array_unique($issueCols)),
            'examples' => $examples,
            'special_char_count' => $specialCount,
            'special_char_columns' => array_values(array_unique($specialCols)),
            'special_char_examples' => $specialExamples,
        ];
    }

    /**
     * Evaluate whether a candidate sentinel code lies anomalously outside a column's distribution.
     *
     * @param float $cand
     * @param array $reservoir
     * @return string|null
     */
    private function evaluateSentinelCandidate(float $cand, array $reservoir): ?string
    {
        $others = [];
        foreach ($reservoir as $v) {
            if (abs($v - $cand) >= 1e-9) {
                $others[] = $v;
            }
        }
        $n = count($others);
        if ($n < 3) {
            return null;
        }
        sort($others, SORT_NUMERIC);
        $min = $others[0];
        $max = $others[$n - 1];
        $q1 = $this->percentileSorted($others, 0.25);
        $q3 = $this->percentileSorted($others, 0.75);
        $iqr = max(0.0, $q3 - $q1);

        if ($cand < 0.0) {
            if (abs($cand - (-99.0)) < 1e-9) {
                if ($min >= 0.0 && $max <= 200.0) {
                    return 'Negative -99 in an otherwise non-negative column (' . $this->formatFloat($min) . '..' . $this->formatFloat($max) . ')';
                }
                if ($cand < $q1 - 5.0 * max($iqr, 1.0)) {
                    return 'Extreme negative outlier compared to IQR (' . $this->formatFloat($q1) . '..' . $this->formatFloat($q3) . ')';
                }
                return null;
            }
            if ($min >= 0.0) {
                return 'Negative sentinel value in an otherwise non-negative column (' . $this->formatFloat($min) . '..' . $this->formatFloat($max) . ')';
            }
            if ($cand < $q1 - 3.0 * max($iqr, 1.0)) {
                return 'Far below column IQR (' . $this->formatFloat($q1) . '..' . $this->formatFloat($q3) . ')';
            }
            return null;
        }

        if ($cand > $q3 + 3.0 * max($iqr, 1.0) && $max < $cand * 0.5) {
            return 'Far above remaining values (max ' . $this->formatFloat($max) . ')';
        }
        return null;
    }

    /**
     * Build downstream PANDORA preprocessing recommendations using canonical preprocessing.js names.
     *
     * @param array $numericCols
     * @param array $profiles
     * @param array $headers
     * @param array $numStats
     * @param array $colNaAfter
     * @param array $colFreqSmall
     * @param array $colFreqOverflow
     * @param int   $rows
     * @param int   $cols
     * @param int   $compRowsChecked
     * @param int   $compSumOne
     * @param int   $compSumHundred
     * @param int   $censoredCount
     * @param int   $excelGeneCount
     * @return array
     */
    private function buildMlRecommendations(
        array $numericCols,
        array $profiles,
        array $headers,
        array $numStats,
        array $colNaAfter,
        array $colFreqSmall,
        array $colFreqOverflow,
        int $rows,
        int $cols,
        int $compRowsChecked,
        int $compSumOne,
        int $compSumHundred,
        int $censoredCount,
        int $excelGeneCount
    ): array {
        $details = [];
        $notes = [];
        $assayCues = [];

        $zvCount = 0;
        $nzvCount = 0;
        $skewCount = 0;
        $totalNumCells = 0;
        $totalNumNa = 0;
        $minSd = null;
        $maxSd = null;
        $nonNegNumCols = 0;
        $cytokineCols = [];
        $pctCols = [];

        foreach ($numericCols as $c) {
            $ns = $numStats[$c];
            $totalNumCells += $rows;
            $totalNumNa += $colNaAfter[$c];
            $h = $this->displayHeader($headers[$c], $c);

            if ($ns['n'] >= 1 && $ns['min'] !== null && $ns['max'] !== null) {
                if ($ns['min'] >= 0.0) {
                    $nonNegNumCols++;
                }
                if ($ns['min'] == $ns['max'] && $ns['n'] >= 2) {
                    $zvCount++;
                } elseif ($ns['n'] >= 2) {
                    $sd = sqrt(max(0.0, $ns['m2'] / ($ns['n'] - 1)));
                    if ($sd > 0.0) {
                        $minSd = ($minSd === null) ? $sd : min($minSd, $sd);
                        $maxSd = ($maxSd === null) ? $sd : max($maxSd, $sd);
                    }
                    if ($ns['n'] >= 3 && $ns['m2'] > 0.0) {
                        $m2Pop = $ns['m2'] / $ns['n'];
                        $m3Pop = $ns['m3'] / $ns['n'];
                        $denom = pow($m2Pop, 1.5);
                        if ($denom > 0.0 && abs($m3Pop / $denom) > 2.0) {
                            $skewCount++;
                        }
                    }
                }
            }

            if ($rows >= 20 && !$colFreqOverflow[$c] && count($colFreqSmall[$c]) >= 2) {
                $freqs = array_values($colFreqSmall[$c]);
                rsort($freqs, SORT_NUMERIC);
                if ($freqs[1] > 0 && ($freqs[0] / $freqs[1]) >= 19.0 && (count($freqs) / $rows) <= 0.10) {
                    $nzvCount++;
                }
            }

            $unit = $profiles[$c]['dominant_unit'];
            if (
                preg_match('/(?:^|[^a-z0-9])(il[-_ ]?\d+|ifn|tnf|tgf|cxcl\d*|ccl\d*|mcp[-_ ]?\d*|mip[-_ ]?\d*|gm[-_ ]?csf|vegf|crp|titer|igg|igm|iga)(?:$|[^a-z0-9])/i', $h) === 1
                || in_array($unit, ['pg/mL', 'ng/mL', 'IU/mL'], true)
            ) {
                $this->addUniqueCapped($cytokineCols, $h, 8);
            }
            if ($unit === '%') {
                $this->addUniqueCapped($pctCols, $h, 8);
            }
        }

        $numColCount = count($numericCols);
        $hasDomainTransform = false;

        if ((count($cytokineCols) >= 2 || $censoredCount > 0) && $numColCount > 0 && ($nonNegNumCols / $numColCount) >= 0.70) {
            $assayCues[] = [
                'key' => 'cytokine',
                'label' => 'Cytokine / Titer Assay',
                'reason' => count($cytokineCols) >= 2
                    ? 'Detected immune/cytokine marker columns (' . implode(', ', array_slice($cytokineCols, 0, 4)) . ').'
                    : 'Detected left/right-censored quantitative readings consistent with assay detection limits.',
                'columns' => $cytokineCols,
            ];
            $details['log2_lod'] = 'Train-learned LOD/2 log2 scaling stabilizes skewed non-negative cytokine/titer measurements.';
            $hasDomainTransform = true;
        }

        $isCompositional = (count($pctCols) >= 3)
            || ($compRowsChecked >= 3 && (($compSumOne / $compRowsChecked) >= 0.70 || ($compSumHundred / $compRowsChecked) >= 0.70));
        if ($isCompositional && !$hasDomainTransform) {
            $assayCues[] = [
                'key' => 'compositional',
                'label' => 'Compositional / Proportions',
                'reason' => count($pctCols) >= 3
                    ? 'Multiple columns carry percentage (%) units.'
                    : 'Numeric columns sum closely to a constant total (1 or 100) across sampled rows.',
                'columns' => $pctCols,
            ];
            $details['clr'] = 'Centered Log-Ratio (CLR) accounts for constant-sum constraints in relative abundance or cell-frequency data.';
            $hasDomainTransform = true;
        }

        if ($zvCount > 0) {
            $details['zv'] = 'Removes ' . $zvCount . ' zero-variance numeric column' . ($zvCount === 1 ? '' : 's') . ' before modeling.';
        }
        if ($nzvCount > 0) {
            $details['nzv'] = 'Filters ' . $nzvCount . ' near-zero-variance numeric column' . ($nzvCount === 1 ? '' : 's') . '.';
        }

        if ($totalNumCells > 0 && $totalNumNa > 0) {
            $naRate = $totalNumNa / $totalNumCells;
            if ($naRate <= 0.10 && $rows >= 20 && $rows <= 2000 && $numColCount >= 3 && $numColCount <= 100) {
                $details['knnImpute'] = sprintf('Mild numeric missingness (%.1f%%) is well suited for k-NN imputation inside resampling folds.', $naRate * 100.0);
            } else {
                $details['medianImpute'] = sprintf('Imputes %.1f%% missing numeric entries robustly using per-fold training medians.', $naRate * 100.0);
            }
        }

        if ($numColCount > 0 && $skewCount >= 1 && ($skewCount / $numColCount) >= 0.20) {
            $details['YeoJohnson'] = $skewCount . ' numeric column' . ($skewCount === 1 ? ' is' : 's are') . ' strongly skewed (|skewness| > 2).';
        }

        if ($minSd !== null && $maxSd !== null && ($maxSd / $minSd) >= 10.0) {
            $details['center'] = 'Centers features spanning different numeric magnitudes before distance- or penalty-based models.';
            $details['scale'] = 'Standardizes unit variance (feature SD ratio ~ ' . $this->formatFloat(round($maxSd / $minSd, 1)) . 'x).';
        } elseif ($numColCount >= 2 && count($details) > 0) {
            $details['center'] = 'Centers numeric predictors to zero mean within each fold.';
            $details['scale'] = 'Scales numeric predictors to unit variance within each fold.';
        }

        $methods = [];
        foreach (self::PREPROCESS_ORDER as $m) {
            if (isset($details[$m])) {
                $methods[] = $m;
            }
        }

        if ($rows > 0 && $rows < 20) {
            $notes[] = 'Small sample size (n = ' . $rows . '): prefer regularized models with repeated cross-validation or LOOCV to avoid overfitting.';
        }
        if ($rows >= 2 && $cols > 5 * $rows) {
            $notes[] = 'High-dimensional geometry (p = ' . $cols . ' >> n = ' . $rows . '): consider univariate filtering, PCA, or penalized models (glmnet).';
        }

        // Check low-cardinality categorical columns for tiny classes or > 3:1 imbalance
        $totalColsChecked = min(count($profiles), 100);
        for ($c = 0; $c < $totalColsChecked; $c++) {
            if ($profiles[$c]['is_numeric'] || $colFreqOverflow[$c]) {
                continue;
            }
            $cnts = array_values($colFreqSmall[$c]);
            $k = count($cnts);
            if ($k >= 2 && $k <= 10) {
                sort($cnts, SORT_NUMERIC);
                $minC = $cnts[0];
                $maxC = $cnts[$k - 1];
                $h = $this->displayHeader($headers[$c], $c);
                if ($minC < 5 && $rows >= 10) {
                    $notes[] = 'Column "' . $h . '" has a rare class with only ' . $minC . ' sample' . ($minC === 1 ? '' : 's') . '; stratified k-fold may require fewer folds if used as outcome.';
                    break;
                }
                if ($minC > 0 && ($maxC / $minC) > 3.0) {
                    $notes[] = sprintf('Column "%s" is imbalanced (%.1f:1 majority-to-minority ratio); consider PR-AUC / balanced accuracy if used as outcome.', $h, $maxC / $minC);
                    break;
                }
            }
        }

        if ($excelGeneCount > 0) {
            $notes[] = 'Verify Excel date-mangled identifiers (' . $excelGeneCount . ' flagged) against upstream instrument exports before pathway analysis.';
        }

        return [
            'methods' => $methods,
            'details' => empty($details) ? new \stdClass() : $details,
            'notes' => $notes,
            'assay_cues' => $assayCues,
        ];
    }

    /**
     * Build a single-sentence diagnostic summary suitable for upload rejection banners.
     *
     * @param array    $encInfo
     * @param array    $dialect
     * @param string   $delimiter
     * @param int      $rowsTotal
     * @param int      $colsTotal
     * @param int|null $unclosedQuoteLine
     * @param array    $blocking
     * @param array    $safeFixes
     * @param int      $scoreBefore
     * @param int      $scoreAfter
     * @return string
     */
    private function buildSummaryText(
        array $encInfo,
        array $dialect,
        string $delimiter,
        int $rowsTotal,
        int $colsTotal,
        ?int $unclosedQuoteLine,
        array $blocking,
        array $safeFixes,
        int $scoreBefore,
        int $scoreAfter
    ): string {
        if ($unclosedQuoteLine !== null) {
            return 'Detected an unclosed double quote near line ' . $unclosedQuoteLine . ' — inspect and repair quoting before uploading.';
        }
        if ($colsTotal < 3) {
            return 'Only ' . $colsTotal . ' column' . ($colsTotal === 1 ? '' : 's') . ' detected across ' . $rowsTotal . ' rows; PANDORA requires a comma-delimited CSV with at least 3 columns.';
        }
        if ($delimiter !== ',' || $dialect['detected_skip_rows'] > 0 || $encInfo['encoding'] !== 'UTF-8') {
            $clues = [];
            if ($delimiter !== ',') {
                $clues[] = $this->describeDelimiter($delimiter) . ' delimiter with ' . $colsTotal . ' columns';
            }
            if ($dialect['detected_skip_rows'] > 0) {
                $clues[] = $dialect['detected_skip_rows'] . ' preamble row' . ($dialect['detected_skip_rows'] === 1 ? '' : 's');
            }
            if ($encInfo['encoding'] !== 'UTF-8') {
                $clues[] = $encInfo['encoding'] . ' encoding';
            }
            return 'Detected ' . implode(', ', $clues) . ' — open Data Doctor to convert cleanly to comma-delimited UTF-8 CSV.';
        }
        if (count($blocking) > 0) {
            return $blocking[0]['title'] . '.';
        }
        if (count($safeFixes) > 0) {
            return 'Found ' . count($safeFixes) . ' fixable formatting issue' . (count($safeFixes) === 1 ? '' : 's')
                . ' across ' . $rowsTotal . ' rows x ' . $colsTotal . ' columns (readiness ' . $scoreBefore . ' -> ' . $scoreAfter . ').';
        }
        return 'Dataset looks clean (' . $rowsTotal . ' rows x ' . $colsTotal . ' columns, UTF-8 comma CSV, readiness ' . $scoreBefore . '/100).';
    }

    /**
     * Build a minimal report when the file has no readable rows.
     *
     * @param array $encInfo
     * @param array $dialect
     * @return array
     */
    private function buildEmptyFileReport(array $encInfo, array $dialect): array
    {
        $blocking = [
            $this->makeIssue(
                'empty_file',
                null,
                'error',
                'File contains no tabular header or data rows',
                'An empty CSV cannot be profiled or uploaded into PANDORA Workspace.',
                'Confirm the exported file is non-empty and reduce "Skip top rows" if preamble skipping passed the end of the file.',
                0,
                [],
                []
            ),
        ];

        return [
            'encoding' => $encInfo['encoding'],
            'has_bom' => $encInfo['has_bom'],
            'line_endings' => $encInfo['line_endings'],
            'has_nul_bytes' => $encInfo['has_nul_bytes'],
            'sep_directive' => $dialect['sep_directive'],
            'detected_delimiter' => $dialect['detected_delimiter'],
            'detected_skip_rows' => $dialect['detected_skip_rows'],
            'rows_total' => 0,
            'cols_total' => 0,
            'scanned_rows' => 0,
            'is_sampled' => false,
            'unclosed_quote_line' => null,
            'rescued_numeric_cols' => 0,
            'score_before' => 0,
            'score_after' => 0,
            'has_blocking' => true,
            'has_fixable' => false,
            'summary_text' => 'File contains no readable tabular rows or column headers.',
            'blocking' => $blocking,
            'safe_fixes' => [],
            'optional_fixes' => [],
            'advisories' => [],
            'missing_tokens' => [],
            'detected_sentinels' => [],
            'column_diagnostics' => [],
            'ml_recommendations' => [
                'methods' => [],
                'details' => new \stdClass(),
                'notes' => [],
                'assay_cues' => [],
            ],
            'sample' => [
                'headers' => [],
                'rows' => [],
            ],
        ];
    }

    /**
     * Score candidate delimiters across sampled non-empty, non-comment lines.
     *
     * @param string[] $lines
     * @return string
     */
    private function scoreDelimiters(array $lines): string
    {
        $total = count($lines);
        if ($total === 0) {
            return ',';
        }

        $bestDelimiter = ',';
        $bestScore = -1.0;

        foreach (self::CANDIDATE_DELIMITERS as $d) {
            $widths = [];
            $freq = [];
            $unclosedCount = 0;

            foreach ($lines as $line) {
                $inQuotes = false;
                $fields = $this->parseRfc4180Line($line, $d, $inQuotes);
                $w = count($fields);
                $widths[] = $w;
                if ($inQuotes) {
                    $unclosedCount++;
                }
                if ($w >= 2) {
                    if (!isset($freq[$w])) {
                        $freq[$w] = 0;
                    }
                    $freq[$w]++;
                }
            }

            if (empty($freq)) {
                continue;
            }

            $modalW = 0;
            $modalCount = 0;
            foreach ($freq as $w => $cnt) {
                if ($cnt > $modalCount || ($cnt === $modalCount && $w > $modalW)) {
                    $modalW = $w;
                    $modalCount = $cnt;
                }
            }

            $firstIdx = 0;
            for ($i = 0; $i < $total; $i++) {
                if ($widths[$i] === $modalW) {
                    $firstIdx = $i;
                    break;
                }
            }
            $tailLen = max(1, $total - $firstIdx);
            $tailConsistency = $modalCount / $tailLen;
            $overallConsistency = $modalCount / $total;
            $headerMatches = ($widths[0] === $modalW) ? 10.0 : 0.0;
            $widthBonus = ($modalW >= 3 ? 2.5 : 0.8) * $modalCount;
            $score = $widthBonus + ($tailConsistency * 22.0) + ($overallConsistency * 12.0) + $headerMatches + min($modalW, 40) * 0.25 - ($unclosedCount * 2.5);

            if ($score > $bestScore) {
                $bestScore = $score;
                $bestDelimiter = $d;
            }
        }

        return $bestDelimiter;
    }

    /**
     * Detect leading blank lines, # comments, and narrow banner/title lines before the header.
     *
     * @param string[] $rawLines
     * @param int      $startIdx
     * @param string   $delimiter
     * @return int
     */
    private function detectPreambleSkipRows(array $rawLines, int $startIdx, string $delimiter): int
    {
        $freq = [];
        $lineWidths = [];
        $limit = count($rawLines);

        for ($i = $startIdx; $i < $limit; $i++) {
            $t = trim($rawLines[$i]);
            if ($t === '' || $t[0] === '#') {
                $lineWidths[$i] = 0;
                continue;
            }
            $inQuotes = false;
            $w = count($this->parseRfc4180Line($rawLines[$i], $delimiter, $inQuotes));
            $lineWidths[$i] = $w;
            if ($w >= 3) {
                if (!isset($freq[$w])) {
                    $freq[$w] = 0;
                }
                $freq[$w]++;
            }
        }

        $modalWidth = 0;
        $modalCount = 0;
        foreach ($freq as $w => $cnt) {
            if ($cnt > $modalCount || ($cnt === $modalCount && $w > $modalWidth)) {
                $modalWidth = $w;
                $modalCount = $cnt;
            }
        }

        $minHeaderWidth = ($modalWidth >= 3) ? max(3, (int) ceil($modalWidth * 0.5)) : 0;
        $maxSkip = min(50, $limit - 1);

        for ($i = $startIdx; $i <= $maxSkip; $i++) {
            $t = trim($rawLines[$i]);
            if ($t === '' || $t[0] === '#') {
                continue;
            }
            if ($modalWidth >= 3 && $lineWidths[$i] < $minHeaderWidth) {
                continue;
            }
            return $i;
        }

        return min(50, $startIdx);
    }

    /**
     * Split a single physical line according to RFC 4180 quoting rules (PHP 7.3+ safe).
     *
     * @param string $line
     * @param string $delimiter
     * @param bool   $inQuotes
     * @return string[]
     */
    private function parseRfc4180Line(string $line, string $delimiter, bool &$inQuotes): array
    {
        $inQuotes = false;
        if (strpos($line, '"') === false) {
            return explode($delimiter, $line);
        }

        $fields = [];
        $buf = '';
        $atStart = true;
        $len = strlen($line);

        for ($i = 0; $i < $len; $i++) {
            $ch = $line[$i];
            if ($inQuotes) {
                if ($ch === '"') {
                    if ($i + 1 < $len && $line[$i + 1] === '"') {
                        $buf .= '"';
                        $i++;
                    } else {
                        $inQuotes = false;
                    }
                } else {
                    $buf .= $ch;
                }
            } else {
                if ($atStart && $ch === '"') {
                    $inQuotes = true;
                    $atStart = false;
                } elseif ($ch === $delimiter) {
                    $fields[] = $buf;
                    $buf = '';
                    $atStart = true;
                } else {
                    $buf .= $ch;
                    $atStart = false;
                }
            }
        }

        $fields[] = $buf;
        return $fields;
    }

    /**
     * Heuristic detecting likely feature-in-rows (transposed) matrices.
     *
     * @param string[] $trimmedHeaders
     * @param array    $profiles
     * @param int      $rowsTotal
     * @param int      $colsTotal
     * @return bool
     */
    private function detectSuspectedTransposed(array $trimmedHeaders, array $profiles, int $rowsTotal, int $colsTotal): bool
    {
        if ($rowsTotal < 2 || $colsTotal < 6) {
            return false;
        }
        if ($profiles[0]['is_numeric']) {
            return false;
        }

        $restCols = $colsTotal - 1;
        $numRest = 0;
        $sampleHeaderHits = 0;
        for ($c = 1; $c < $colsTotal; $c++) {
            if ($profiles[$c]['is_numeric'] || $profiles[$c]['dominant_unit'] !== null) {
                $numRest++;
            }
            if (preg_match('/^(?:sample|subj|subject|patient|pt|ctrl|control|case|treat|treated|donor|rep|gsm\d|tcga|s\d+|p\d+)/i', $trimmedHeaders[$c]) === 1) {
                $sampleHeaderHits++;
            }
        }
        $numRatio = $numRest / max(1, $restCols);

        $h0 = $trimmedHeaders[0];
        $looksLikeFeatureHeader = (preg_match('/^(?:gene|genes|gene_?id|gene_?symbol|gene_?name|symbol|hgnc|probe|probe_?id|feature|feature_?id|feature_?name|protein|protein_?id|uniprot|ensembl|transcript|metabolite|cytokine|analyte|marker|peptide|mirna|otu|asv|taxon|pathway)$/i', $h0) === 1);
        if ($looksLikeFeatureHeader && $numRatio >= 0.60 && $colsTotal >= 6) {
            return true;
        }

        $looksLikeSampleHeader = (preg_match('/^(?:sample|patient|subject|donor|case|outcome|group|class|label|status|response|condition)/i', $h0) === 1);
        if (!$looksLikeSampleHeader && $colsTotal >= 12 && $rowsTotal <= 15 && $colsTotal >= ($rowsTotal * 2.5)) {
            if ($numRatio >= 0.70 && ($sampleHeaderHits / max(1, $restCols)) >= 0.50) {
                return true;
            }
        }

        return false;
    }

    /**
     * Extract canonical dot-decimal string from a numeric substring inside unit values.
     *
     * @param string      $rawNum
     * @param bool        $allowEu
     * @param bool        $allowThousands
     * @param bool        $preferEu
     * @param string|null $subKind
     * @return string|null
     */
    private function extractCanonicalNumber(
        string $rawNum,
        bool $allowEu,
        bool $allowThousands,
        bool $preferEu,
        ?string &$subKind = null
    ): ?string {
        $subKind = null;
        if ($this->isStandardNumber($rawNum)) {
            return $rawNum;
        }
        if ($preferEu && $allowEu) {
            $eu = $this->parseEuropeanDecimal($rawNum, true);
            if ($eu !== null) {
                $subKind = 'decimal_comma';
                return $eu;
            }
        }
        if ($allowEu) {
            $euStrict = $this->parseEuropeanDecimal($rawNum, false);
            if ($euStrict !== null) {
                $subKind = 'decimal_comma';
                return $euStrict;
            }
        }
        if ($allowThousands) {
            $thou = $this->parseThousandsNumber($rawNum);
            if ($thou !== null) {
                $subKind = 'thousands';
                return $thou;
            }
        }
        return null;
    }

    /**
     * Split any incomplete trailing UTF-8 byte sequence from a streaming buffer.
     *
     * @param string $buf
     * @return string[] [completeBody, trailingCarry]
     */
    private function splitTrailingUtf8(string $buf): array
    {
        $len = strlen($buf);
        if ($len === 0) {
            return ['', ''];
        }
        $last = ord($buf[$len - 1]);
        if ($last < 0x80) {
            return [$buf, ''];
        }

        $cont = 0;
        $i = $len - 1;
        while ($i >= 0 && $cont < 3 && (ord($buf[$i]) & 0xC0) === 0x80) {
            $cont++;
            $i--;
        }
        if ($i < 0) {
            return [$buf, ''];
        }
        $lead = ord($buf[$i]);
        $expected = 0;
        if ($lead >= 0xC2 && $lead <= 0xDF) {
            $expected = 2;
        } elseif ($lead >= 0xE0 && $lead <= 0xEF) {
            $expected = 3;
        } elseif ($lead >= 0xF0 && $lead <= 0xF4) {
            $expected = 4;
        }
        $have = $len - $i;
        if ($expected > 0 && $have < $expected) {
            return [substr($buf, 0, $i), substr($buf, $i)];
        }
        return [$buf, ''];
    }

    /**
     * Convert a chunk from UTF-16LE, UTF-16BE, or Windows-1252 to UTF-8.
     *
     * @param string $data
     * @param string $fromEncoding
     * @return string
     */
    private function convertEncodingChunk(string $data, string $fromEncoding): string
    {
        if (function_exists('mb_convert_encoding')) {
            $converted = @mb_convert_encoding($data, 'UTF-8', $fromEncoding);
            if (is_string($converted)) {
                return $converted;
            }
        }
        if (function_exists('iconv')) {
            $converted = @iconv($fromEncoding, 'UTF-8//IGNORE', $data);
            if (is_string($converted)) {
                return $converted;
            }
        }
        if ($fromEncoding === 'Windows-1252' && function_exists('utf8_encode')) {
            return @utf8_encode($data);
        }
        return $data;
    }

    /**
     * Choose the canonical spelling among case/whitespace variants (modal frequency wins).
     *
     * @param array<string, int> $variants
     * @return string
     */
    private function pickCanonicalLabel(array $variants): string
    {
        $best = '';
        $bestCount = -1;
        $bestStyle = -1;

        foreach ($variants as $label => $cnt) {
            $hasUpper = (preg_match('/[A-Z]/', $label) === 1);
            $hasLower = (preg_match('/[a-z]/', $label) === 1);
            $hasDoubleSpace = (strpos($label, '  ') !== false);
            $style = ($hasUpper && $hasLower ? 2 : ($hasUpper ? 1 : 0)) - ($hasDoubleSpace ? 3 : 0);

            if (
                $cnt > $bestCount
                || ($cnt === $bestCount && $style > $bestStyle)
                || ($cnt === $bestCount && $style === $bestStyle && strcmp($label, $best) < 0)
            ) {
                $best = $label;
                $bestCount = $cnt;
                $bestStyle = $style;
            }
        }

        return $best;
    }

    /**
     * Online update for count, mean, M2, M3, min, max (Pébay/Terriberry single-pass algorithm).
     *
     * @param array $ns
     * @param float $x
     * @return void
     */
    private function updateOnlineMoments(array &$ns, float $x): void
    {
        if (!is_finite($x)) {
            return;
        }
        $n1 = $ns['n'];
        $n = $n1 + 1;
        $delta = $x - $ns['mean'];
        $deltaN = $delta / $n;
        $term1 = $delta * $deltaN * $n1;
        $ns['mean'] += $deltaN;
        $ns['m3'] += $term1 * $deltaN * ($n - 2) - 3.0 * $deltaN * $ns['m2'];
        $ns['m2'] += $term1;
        $ns['n'] = $n;
        if ($ns['min'] === null || $x < $ns['min']) {
            $ns['min'] = $x;
        }
        if ($ns['max'] === null || $x > $ns['max']) {
            $ns['max'] = $x;
        }
        if ($x == 0.0) {
            $ns['zeros']++;
        }
    }

    /**
     * Compute linear-interpolated percentile from a sorted non-empty numeric array.
     *
     * @param float[] $sorted
     * @param float   $p
     * @return float
     */
    private function percentileSorted(array $sorted, float $p): float
    {
        $n = count($sorted);
        if ($n === 1) {
            return $sorted[0];
        }
        $pos = $p * ($n - 1);
        $lo = (int) floor($pos);
        $hi = (int) ceil($pos);
        if ($lo === $hi) {
            return $sorted[$lo];
        }
        $frac = $pos - $lo;
        return $sorted[$lo] + ($sorted[$hi] - $sorted[$lo]) * $frac;
    }

    /**
     * Infer raw parsed column type (as standard fread() would see it before Doctor fixes).
     *
     * @param array $prof
     * @param int   $keptRows
     * @return string
     */
    private function inferRawType(array $prof, int $keptRows): string
    {
        if ($keptRows === 0 || $prof['non_empty_count'] === 0) {
            return 'empty';
        }
        if ($prof['is_pure_boolean']) {
            return 'boolean';
        }
        $hasBlockingText = ($prof['na_token_hits'] > 0
            || $prof['has_eu_decimal']
            || $prof['has_thousands']
            || $prof['dominant_unit'] !== null
            || $prof['censored_hits'] > 0
            || $prof['mixed_hits'] > 0);
        if ($prof['std_num'] > 0 && !$hasBlockingText && $prof['std_num'] === $prof['non_missing']) {
            return 'numeric';
        }
        return 'categorical';
    }

    /**
     * Infer post-cleaning column type given the active cleaning options.
     *
     * @param array $prof
     * @param array $opts
     * @param int   $keptRows
     * @param int   $naAfter
     * @return string
     */
    private function inferCleanedType(array $prof, array $opts, int $keptRows, int $naAfter): string
    {
        if ($keptRows === 0 || $naAfter >= $keptRows) {
            return 'empty';
        }
        if ($prof['is_pure_boolean'] || ($prof['is_mixed_boolean'] && $opts['standardize_booleans'])) {
            return 'boolean';
        }
        $canNumeric = $prof['is_numeric'] || ($prof['dominant_unit'] !== null && $opts['strip_units']);
        if (!$canNumeric) {
            return 'categorical';
        }
        if ($prof['na_token_hits'] > 0 && !$opts['standardize_na']) {
            return 'categorical';
        }
        if ($prof['has_eu_decimal'] && !$opts['fix_decimal_comma']) {
            return 'categorical';
        }
        if ($prof['has_thousands'] && !$opts['strip_thousands']) {
            return 'categorical';
        }
        if ($prof['dominant_unit'] !== null && !$opts['strip_units']) {
            return 'categorical';
        }
        if ($prof['censored_hits'] > 0 && $opts['censored_policy'] === 'keep') {
            return 'categorical';
        }
        if ($prof['mixed_hits'] > 0 && !$opts['coerce_mixed_numeric']) {
            return 'categorical';
        }
        return 'numeric';
    }

    /**
     * Check whether a decoded CSV row contains only empty/whitespace values.
     *
     * @param array $row
     * @return bool
     */
    private function isEmptyRow(array $row): bool
    {
        foreach ($row as $cell) {
            if (trim((string) $cell) !== '') {
                return false;
            }
        }
        return true;
    }

    /**
     * Check whether a header string matches typical identifier names.
     *
     * @param string $header
     * @return bool
     */
    private function isIdLikeHeader(string $header): bool
    {
        return preg_match('/^(?:id|sample[_ .-]?id|patient[_ .-]?id|subject[_ .-]?id|row[_ .-]?id|index|accession|barcode|uuid|case[_ .-]?id|donor[_ .-]?id|record[_ .-]?id)$/i', trim($header)) === 1;
    }

    /**
     * Check whether a trimmed cell is in unambiguous or custom missing token lists.
     *
     * @param string $trimmed
     * @param array  $customNaSet
     * @return bool
     */
    private function isUnambiguousMissing(string $trimmed, array $customNaSet): bool
    {
        $low = $this->toLower($trimmed);
        return isset(self::UNAMBIGUOUS_NA_TOKENS[$low]) || isset($customNaSet[$low]);
    }

    /**
     * Construct a standardized diagnostic issue record.
     *
     * @param string      $id
     * @param string|null $optionKey
     * @param string      $severity
     * @param string      $title
     * @param string      $plainWhy
     * @param string      $recommendation
     * @param int         $count
     * @param array       $columns
     * @param array       $examples
     * @return array
     */
    private function makeIssue(
        string $id,
        ?string $optionKey,
        string $severity,
        string $title,
        string $plainWhy,
        string $recommendation,
        int $count,
        array $columns,
        array $examples
    ): array {
        return [
            'id' => $id,
            'option_key' => $optionKey,
            'severity' => $severity,
            'title' => $title,
            'plain_why' => $plainWhy,
            'recommendation' => $recommendation,
            'count' => $count,
            'columns' => array_values($columns),
            'examples' => array_values($examples),
        ];
    }

    /**
     * Build a lookup map keyed by lowercase token.
     *
     * @param string[] $tokens
     * @return array<string, bool>
     */
    private function buildLowerSet(array $tokens): array
    {
        $set = [];
        foreach ($tokens as $tok) {
            $set[$this->toLower($tok)] = true;
        }
        return $set;
    }

    /**
     * Build a lookup structure supporting both string and numeric sentinel equality.
     *
     * @param string[] $values
     * @return array
     */
    private function buildSentinelLookup(array $values): array
    {
        $strings = [];
        $floats = [];
        foreach ($values as $v) {
            $strings[$v] = true;
            $floats[] = (float) $v;
        }
        return ['strings' => $strings, 'floats' => $floats];
    }

    /**
     * Check whether a numeric value matches any configured sentinel entry.
     *
     * @param float  $num
     * @param string $raw
     * @param array  $lookup
     * @return bool
     */
    private function matchesSentinelLookup(float $num, string $raw, array $lookup): bool
    {
        if (isset($lookup['strings'][$raw])) {
            return true;
        }
        foreach ($lookup['floats'] as $f) {
            if (abs($num - $f) < 1e-9) {
                return true;
            }
        }
        return false;
    }

    /**
     * Format a float compactly without trailing decimal noise.
     *
     * @param float $val
     * @return string
     */
    private function formatFloat(float $val): string
    {
        if (abs($val) == 0.0) {
            return '0';
        }
        return sprintf('%.12g', $val);
    }

    /**
     * Lowercase UTF-8 string safely with mbstring fallback.
     *
     * @param string $s
     * @return string
     */
    private function toLower(string $s): string
    {
        if (function_exists('mb_strtolower')) {
            return mb_strtolower($s, 'UTF-8');
        }
        return strtolower($s);
    }

    /**
     * Human-readable name for a single-character delimiter.
     *
     * @param string $d
     * @return string
     */
    private function describeDelimiter(string $d): string
    {
        if ($d === ';') {
            return 'semicolon (;)';
        }
        if ($d === "\t") {
            return 'tab (\\t)';
        }
        if ($d === '|') {
            return 'pipe (|)';
        }
        return 'comma (,)';
    }

    /**
     * Display-safe column header fallback for examples and labels.
     *
     * @param string $name
     * @param int    $index
     * @return string
     */
    private function displayHeader(string $name, int $index): string
    {
        $t = trim($name);
        return ($t !== '') ? $t : ('Column_' . ($index + 1));
    }

    /**
     * Truncate cell preview snippet for diagnostic examples.
     *
     * @param string $s
     * @param int    $max
     * @return string
     */
    private function truncatePreview(string $s, int $max = 36): string
    {
        $flat = str_replace(["\r", "\n", "\t"], ['\\r', '\\n', '\\t'], $s);
        if (strlen($flat) <= $max) {
            return $flat;
        }
        return substr($flat, 0, $max - 3) . '...';
    }

    /**
     * Append a unique string entry onto an array up to a fixed cap.
     *
     * @param array  $list
     * @param string $value
     * @param int    $cap
     * @return void
     */
    private function addUniqueCapped(array &$list, string $value, int $cap): void
    {
        if (count($list) >= $cap) {
            return;
        }
        if (!in_array($value, $list, true)) {
            $list[] = $value;
        }
    }

    /**
     * Coerce scalar option inputs to boolean with fallback default.
     *
     * @param mixed $value
     * @param bool  $default
     * @return bool
     */
    private function toBool($value, bool $default): bool
    {
        if ($value === null) {
            return $default;
        }
        if (is_bool($value)) {
            return $value;
        }
        if (is_int($value) || is_float($value)) {
            return ((int) $value) !== 0;
        }
        if (is_string($value)) {
            $low = strtolower(trim($value));
            if (in_array($low, ['1', 'true', 'yes', 'on'], true)) {
                return true;
            }
            if (in_array($low, ['0', 'false', 'no', 'off', ''], true)) {
                return false;
            }
        }
        return $default;
    }

    /**
     * Create a unique temporary file path inside the system temp directory.
     *
     * @param string $prefix
     * @return string
     */
    private function createTempPath(string $prefix): string
    {
        $tmpBase = \PANDORA\Helpers\Helpers::resolveRuntimePath(null, 'extract');
        $path = @tempnam($tmpBase, $prefix);
        if ($path === false) {
            throw new \RuntimeException('Failed to allocate temporary file for CSV processing.');
        }
        return $path;
    }
}
