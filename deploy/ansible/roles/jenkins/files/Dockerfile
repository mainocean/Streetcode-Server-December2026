# HC-15: Jenkins controller with the plugins baked in, configured by JCasC.
ARG JENKINS_IMAGE=jenkins/jenkins:lts-jdk21
FROM ${JENKINS_IMAGE}

# Owned by root and read-only: the jenkins user must read the list (both
# jenkins-plugin-cli below and the startup copy of /usr/share/jenkins/ref run
# as jenkins), but must not be able to change it. The build context copy is
# 0640 root, so set the mode here instead of inheriting it.
COPY --chmod=0444 plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt

# The base image already runs as jenkins (uid 1000); state it explicitly
USER 1000
