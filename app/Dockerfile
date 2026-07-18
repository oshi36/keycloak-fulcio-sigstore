FROM nginx:1.27-alpine

# nginx's official entrypoint scripts auto-run envsubst on any file in
# NGINX_ENVSUBST_TEMPLATE_DIR, writing the rendered result to
# NGINX_ENVSUBST_OUTPUT_DIR — pointing that at the html root means our page gets
# real values (signer identity, issuer, pod name) substituted in at container
# start, from env vars set on the Deployment. No app server needed for this.
ENV NGINX_ENVSUBST_TEMPLATE_DIR=/etc/nginx/templates
ENV NGINX_ENVSUBST_OUTPUT_DIR=/usr/share/nginx/html
ENV NGINX_ENVSUBST_TEMPLATE_SUFFIX=.template

COPY templates/index.html.template /etc/nginx/templates/index.html.template

EXPOSE 80