# The published frontend is static files on an amd64 OpenResty. Put the same files on an arm64 one.
ARG PUBLISHED
FROM --platform=linux/amd64 ${PUBLISHED} AS published

# The version in the published image.
FROM openresty/openresty:1.31.9.1-alpine
COPY --from=published /usr/local/openresty/nginx/conf/nginx.conf /usr/local/openresty/nginx/conf/nginx.conf
COPY --from=published /usr/local/openresty/nginx/html/build /usr/local/openresty/nginx/html/build
EXPOSE 80
CMD ["/usr/local/openresty/bin/openresty", "-g", "daemon off;"]
