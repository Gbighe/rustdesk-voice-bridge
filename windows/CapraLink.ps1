function Invoke-CapraControl([string]$Command, $Arguments) {
    $tokenPath = Join-Path $env:APPDATA 'CapraLink\rpc.token'
    $token = [IO.File]::ReadAllText($tokenPath).Trim()
    $nonce = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
    $encoding = [Text.UTF8Encoding]::new($false)
    $mac = [Security.Cryptography.HMACSHA256]::new($encoding.GetBytes($token))
    $link = [Net.Sockets.TcpClient]::new()
    try {
        $link.Connect([Net.IPAddress]::Loopback, 47801)
        $link.SendTimeout = 5000
        $link.ReceiveTimeout = 15000
        $stream = $link.GetStream()
        $reader = [IO.StreamReader]::new($stream, $encoding)
        $writer = [IO.StreamWriter]::new($stream, $encoding)
        $writer.AutoFlush = $true
        try {
            $writer.WriteLine((@{nonce=$nonce} | ConvertTo-Json -Compress))
            $reply = $reader.ReadLine() | ConvertFrom-Json -AsHashtable
            $expected = $mac.ComputeHash($encoding.GetBytes('daemon' + $nonce + $reply.nonce))
            $observed = [Convert]::FromHexString($reply.proof)
            if (![Security.Cryptography.CryptographicOperations]::FixedTimeEquals($expected, $observed)) {
                throw 'Local daemon authentication failed'
            }
            $proof = [Convert]::ToHexString($mac.ComputeHash($encoding.GetBytes('client' + $reply.nonce + $nonce))).ToLowerInvariant()
            $writer.WriteLine((@{proof=$proof; cmd=$Command; args=$Arguments} | ConvertTo-Json -Compress -Depth 8))
            $answer = $reader.ReadLine() | ConvertFrom-Json -AsHashtable
            if ($answer.Contains('err')) { throw $answer.err }
            return ,$answer.ok
        } finally {
            $writer.Dispose()
            $reader.Dispose()
        }
    } finally {
        $mac.Dispose()
        $link.Dispose()
    }
}
