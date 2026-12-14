<?php

use Slim\Http\Request;
use Slim\Http\Response;

/**
 * CORS middleware for handling cross-origin request settings.
 *
 * This middleware dynamically sets Access-Control-* headers for all HTTP responses
 * based on configurations defined in the application settings. It specifically handles
 * pre-flight OPTIONS requests by stopping further middleware execution and returning
 * the response immediately with the appropriate CORS headers.
 *
 * @param Request $request The HTTP request object.
 * @param Response $response The HTTP response object.
 * @param callable $next The next middleware or route callable.
 * @return Response The response object with added CORS headers.
 */
$app->add(function (Request $request, Response $response, $next) use ($container) {
    // Retrieve application configuration settings.
    $config = $container->get('Noodlehaus\Config');

    // Define CORS and defensive response headers based on application settings and requirements.
    // Strict-Transport-Security is intentionally omitted so plain-HTTP standalone Docker and LAN installs are not locked onto HTTPS.
    $headers = [
        'Access-Control-Allow-Origin' => $config->get('default.frontend.server.url'), // Allows requests from the configured frontend URL.
        'Access-Control-Allow-Credentials' => 'true', // Allows credentials to be included in the requests.
        'Access-Control-Max-Age' => '60', // Indicates how long the results of a preflight request can be cached.
        'Access-Control-Allow-Methods' => 'GET, POST, PUT, DELETE, PATCH, OPTIONS, HEAD', // Specifies the methods allowed when accessing the resource.
        'Access-Control-Allow-Headers' => 'DNT,User-Agent,X-Requested-With,If-Modified-Since,Cache-Control,Content-Type,Range,Authorization,Origin,Accept,X-Token,X-API-Key,U-Path,X-Pandora-Request-Id,CF-Access-Client-Id,CF-Access-Client-Secret', // Specifies the headers allowed in actual requests.
        'Access-Control-Expose-Headers' => 'Retry-After, Content-Disposition', // Exposes rate-limit Retry-After and download filename for cross-origin clients.
        'X-Content-Type-Options' => 'nosniff',
        'X-Frame-Options' => 'DENY',
        'Referrer-Policy' => 'strict-origin-when-cross-origin',
    ];

    // Prevent browser or intermediary caching on auth, admin, API key, OpenAPI, log, download, and validation responses.
    $requestPath = '/' . ltrim($request->getUri()->getPath(), '/');
    if (
        strpos($requestPath, '/backend/user/') === 0 ||
        strpos($requestPath, '/backend/admin/') === 0 ||
        strpos($requestPath, '/backend/api/') === 0 ||
        strpos($requestPath, '/backend/system/get-log') === 0 ||
        strpos($requestPath, '/backend/system/ready') === 0 ||
        strpos($requestPath, '/backend/system/filesystem/fetch-download/') === 0 ||
        strpos($requestPath, '/backend/system/validation/') === 0
    ) {
        $headers['Cache-Control'] = 'no-store, no-cache, must-revalidate';
        $headers['Pragma'] = 'no-cache';
    }

    // Check if the current request is a pre-flight OPTIONS request.
    if (!$request->isOptions()) {
        // For non-OPTIONS requests, continue with the next middleware or route callable.
        $results = $next($request, $response);

        // Add the CORS headers to the response.
        foreach ($headers as $key => $value) {
            $results = $results->withHeader($key, $value);
        }
        return $results;
    } else {
        // For OPTIONS requests, stop further processing and return 204 No Content with CORS headers.
        $results = $response->withStatus(204);
        foreach ($headers as $key => $value) {
            $results = $results->withHeader($key, $value);
        }
        return $results;
    }
});
